import Foundation
import XCTest
@testable import FarhandCore

final class PairingRecorder: HostServiceDelegate, ClientPairingDelegate, @unchecked Sendable {
    let lock = NSLock()
    var hostPhases: [HostPairingPhase] = []
    var clientPhases: [ClientPairingPhase] = []
    func hostService(_ service: HostService, sessionDidChange phase: HostSessionPhase) {}
    func hostService(_ service: HostService, pairingDidChange phase: HostPairingPhase) { lock.lock(); hostPhases.append(phase); lock.unlock() }
    func hostService(_ service: HostService, signalingDidChange state: SignalingState) {}
    func hostService(_ service: HostService, rejected error: PeerMessageError, from deviceID: String) {}
    func pairing(_ pairing: ClientPairing, didChange phase: ClientPairingPhase) { lock.lock(); clientPhases.append(phase); lock.unlock() }
    var host: HostPairingPhase? { lock.lock(); defer { lock.unlock() }; return hostPhases.last }
    var client: ClientPairingPhase? { lock.lock(); defer { lock.unlock() }; return clientPhases.last }
}

final class PairingFlowTests: XCTestCase {
    func trust() -> TrustStore {
        TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json"))
    }

    func spin(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return false
    }

    /// QR -> request -> matching codes on both screens -> approve -> both trust each other.
    func testPairingFlowMatchingCodesAndApproval() throws {
        let hostID = DeviceIdentity.generate(), clientID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        let hostTrust = trust(), clientTrust = trust()
        let rec = PairingRecorder()
        let host = HostService(identity: hostID, trust: hostTrust, transport: room.endpoint(deviceID: hostID.deviceID), api: nil,
                               hostName: "Studio Mac", iceProvider: { IceConfig(servers: [], forceRelay: false) })
        host.delegate = rec
        host.delegateQueue = DispatchQueue(label: "d")
        host.start()
        XCTAssertTrue(spin(2) { if case .connected = host.transportStateForTests { return true }; return false })

        let t0 = Date()
        host.openPairing()
        XCTAssertTrue(spin(2) { if case .showingCode = rec.host { return true }; return false })
        guard case .showingCode(let invite, _)? = rec.host else { return XCTFail() }

        // The client only has what the QR shows.
        let scanned = try PairingInvite(url: invite.url)
        let pairing = ClientPairing(invite: scanned, identity: clientID, trust: clientTrust,
                                    transport: room.endpoint(deviceID: clientID.deviceID), deviceName: "Alex's iPhone")
        pairing.delegate = rec
        pairing.delegateQueue = DispatchQueue(label: "c")
        pairing.start()

        XCTAssertTrue(spin(3) {
            if case .confirming? = rec.host, case .showCode? = rec.client { return true }
            return false
        })
        guard case .confirming(let name, let cid, let hostCode)? = rec.host, case .showCode(let clientCode)? = rec.client else { return XCTFail() }
        XCTAssertEqual(name, "Alex's iPhone")
        XCTAssertEqual(cid, clientID.deviceID)
        XCTAssertEqual(hostCode, clientCode, "both screens must show the same code")
        XCTAssertEqual(hostCode.count, 6)

        host.approvePairing()
        XCTAssertTrue(spin(3) { if case .paired? = rec.client { return true }; return false })
        let ms = Date().timeIntervalSince(t0) * 1000
        print("METRIC pairing_protocol_ms=\(Int(ms)) (excludes human scan/approve time)")
        XCTAssertNotNil(hostTrust.peer(clientID.deviceID))
        XCTAssertEqual(clientTrust.peer(hostID.deviceID)?.ed25519, hostID.ed25519Public)
        XCTAssertEqual(clientTrust.peer(hostID.deviceID)?.name, "Studio Mac")
        XCTAssertTrue(spin(1) { if case .finished = rec.host { return true }; return false })
        XCTAssertFalse(room.pairingWindowOpen, "window closes after one pairing")
    }

    /// A photo of an old QR can't be reused after the secret rotates, and a wrong secret fails the MAC.
    func testWrongSecretIsIgnored() throws {
        let hostID = DeviceIdentity.generate(), clientID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        let rec = PairingRecorder()
        let host = HostService(identity: hostID, trust: trust(), transport: room.endpoint(deviceID: hostID.deviceID), api: nil,
                               hostName: "Mac", iceProvider: { IceConfig(servers: [], forceRelay: false) })
        host.delegate = rec
        host.delegateQueue = DispatchQueue(label: "d")
        host.start()
        _ = spin(1) { false }
        host.openPairing()
        XCTAssertTrue(spin(2) { if case .showingCode = rec.host { return true }; return false })
        guard case .showingCode(var invite, _)? = rec.host else { return XCTFail() }
        invite.inviteSecret = Data.random(16)
        let pairing = ClientPairing(invite: invite, identity: clientID, trust: trust(), transport: room.endpoint(deviceID: clientID.deviceID), deviceName: "Evil")
        pairing.delegate = rec
        pairing.delegateQueue = DispatchQueue(label: "c")
        pairing.start()
        _ = spin(1.5) { false }
        if case .confirming? = rec.host { XCTFail("host must not accept a request with a bad MAC") }
        if case .showCode? = rec.client { XCTFail("client must not get a code") }
        pairing.cancel()
    }
}

final class TrustStoreRoleTests: XCTestCase {
    func testHostAndClientStoresAreSeparate() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("trust-roles-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hosts = TrustStore.hosts(in: dir), clients = TrustStore.clients(in: dir)
        let b = DeviceIdentity.generate()
        let id = b.deviceID
        hosts.add(TrustedPeer(deviceID: id, ed25519: b.ed25519Public, x25519: b.x25519Public, name: "Mac B", platform: 1))
        XCTAssertNotNil(TrustStore.hosts(in: dir).peer(id))
        XCTAssertNil(clients.peer(id), "a Mac we can control must not be able to control us")
        XCTAssertNil(TrustStore.clients(in: dir).key(for: id))
    }
}
