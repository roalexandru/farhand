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
        guard case .confirming(let pending)? = rec.host, case .showCode(let clientCode)? = rec.client else { return XCTFail() }
        XCTAssertEqual(pending.clientName, "Alex's iPhone")
        XCTAssertEqual(pending.clientID, clientID.deviceID)
        XCTAssertEqual(pending.attemptsLeft, HostService.maxCodeAttempts)
        XCTAssertEqual(clientCode.count, 6)

        // The user types the code the phone shows; the host only approves if it matches its own SAS.
        host.approvePairing(code: clientCode)
        XCTAssertTrue(spin(3) { if case .paired? = rec.client { return true }; return false })
        let ms = Date().timeIntervalSince(t0) * 1000
        print("METRIC pairing_protocol_ms=\(Int(ms)) (excludes human scan/approve time)")
        XCTAssertNotNil(hostTrust.peer(clientID.deviceID))
        XCTAssertEqual(clientTrust.peer(hostID.deviceID)?.ed25519, hostID.ed25519Public)
        XCTAssertEqual(clientTrust.peer(hostID.deviceID)?.name, "Studio Mac")
        XCTAssertTrue(spin(1) { if case .finished = rec.host { return true }; return false })
        XCTAssertFalse(room.pairingWindowOpen, "window closes after one pairing")
    }

    /// Shared setup: a host with an open pairing window and the invite it shows.
    func openHost(_ rec: PairingRecorder, trust hostTrust: TrustStore? = nil) throws -> (HostService, InMemoryRoom, PairingInvite, TrustStore) {
        let hostID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        let t = hostTrust ?? trust()
        let host = HostService(identity: hostID, trust: t, transport: room.endpoint(deviceID: hostID.deviceID), api: nil,
                               hostName: "Mac", iceProvider: { IceConfig(servers: [], forceRelay: false) })
        host.delegate = rec
        host.delegateQueue = DispatchQueue(label: "d")
        host.start()
        XCTAssertTrue(spin(2) { if case .connected = host.transportStateForTests { return true }; return false })
        host.openPairing()
        XCTAssertTrue(spin(2) { if case .showingCode = rec.host { return true }; return false })
        guard case .showingCode(let invite, _)? = rec.host else { throw XCTSkip("no invite") }
        return (host, room, invite, t)
    }

    func startClient(_ room: InMemoryRoom, _ invite: PairingInvite, _ rec: PairingRecorder, name: String) -> (ClientPairing, DeviceIdentity) {
        let id = DeviceIdentity.generate()
        let p = ClientPairing(invite: invite, identity: id, trust: trust(), transport: room.endpoint(deviceID: id.deviceID), deviceName: name)
        p.delegate = rec
        p.delegateQueue = DispatchQueue(label: "c-\(name)")
        p.start()
        return (p, id)
    }

    /// F-03: the host can't be approved without the code shown on the phone, and
    /// wrong codes eventually abandon the attempt without trusting anyone.
    func testWrongCodesNeverApproveAndAbortAfterLimit() throws {
        let rec = PairingRecorder()
        let (host, room, invite, hostTrust) = try openHost(rec)
        let (_, clientID) = startClient(room, invite, rec, name: "Phone")
        XCTAssertTrue(spin(3) { if case .confirming? = rec.host, case .showCode? = rec.client { return true }; return false })
        guard case .showCode(let code)? = rec.client else { return XCTFail() }
        let wrong = code == "000000" ? "111111" : "000000"

        host.approvePairing(code: wrong)
        XCTAssertTrue(spin(1) { if case .confirming(let p)? = rec.host { return p.lastAttemptWrong }; return false })
        guard case .confirming(let p)? = rec.host else { return XCTFail() }
        XCTAssertEqual(p.attemptsLeft, HostService.maxCodeAttempts - 1)
        XCTAssertNil(hostTrust.peer(clientID.deviceID))

        for _ in 1..<HostService.maxCodeAttempts { host.approvePairing(code: wrong) }
        XCTAssertTrue(spin(2) { if case .failed? = rec.host { return true }; return false })
        XCTAssertTrue(spin(2) { if case .rejected? = rec.client { return true }; return false }, "client is told no")
        XCTAssertNil(hostTrust.peer(clientID.deviceID))
        XCTAssertFalse(room.pairingWindowOpen, "the invite is destroyed")

        // Even the right code is useless now.
        host.approvePairing(code: code)
        _ = spin(0.5) { false }
        XCTAssertNil(hostTrust.peer(clientID.deviceID))
    }

    /// F-03: a second valid request during confirmation aborts the attempt
    /// instead of letting whoever arrived first own the dialog.
    func testSecondRequestDuringConfirmationAborts() throws {
        let rec = PairingRecorder()
        let (host, room, invite, hostTrust) = try openHost(rec)
        let (_, firstID) = startClient(room, invite, rec, name: "Attacker")
        XCTAssertTrue(spin(3) { if case .confirming? = rec.host { return true }; return false })
        let rec2 = PairingRecorder()
        let (second, secondID) = startClient(room, invite, rec2, name: "Real phone")
        XCTAssertTrue(spin(3) { if case .failed(let m)? = rec.host { return m.contains("Another device") }; return false })
        XCTAssertTrue(spin(2) { if case .rejected? = rec.client { return true }; return false }, "pending device is rejected")
        XCTAssertFalse(room.pairingWindowOpen)
        host.approvePairing(code: "123456")
        _ = spin(0.5) { false }
        XCTAssertNil(hostTrust.peer(firstID.deviceID))
        XCTAssertNil(hostTrust.peer(secondID.deviceID))
        second.cancel()
    }

    /// The host's store refuses a peer it can't save: the device must be told no and
    /// the attempt fails visibly rather than showing "paired".
    func testHostFailsPairingWhenTrustCannotBeSaved() throws {
        let secrets = InMemoryKeyStore()
        secrets.failure = .keychain(-25308) // errSecInteractionNotAllowed
        let failing = TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json"),
                                 authenticator: StateAuthenticator(secrets: secrets))
        let rec = PairingRecorder()
        let (host, room, invite, hostTrust) = try openHost(rec, trust: failing)
        let (_, clientID) = startClient(room, invite, rec, name: "Phone")
        XCTAssertTrue(spin(3) { if case .confirming? = rec.host, case .showCode? = rec.client { return true }; return false })
        guard case .showCode(let code)? = rec.client else { return XCTFail() }
        host.approvePairing(code: code)
        XCTAssertTrue(spin(3) { if case .failed? = rec.host { return true }; return false })
        XCTAssertTrue(spin(2) { if case .rejected? = rec.client { return true }; return false }, "client is told no")
        XCTAssertNil(hostTrust.peer(clientID.deviceID))
        XCTAssertFalse(room.pairingWindowOpen)
    }

    /// F-03: a hostile name is sanitized in the dialog and in the trust store.
    func testClientNameIsSanitized() throws {
        let rec = PairingRecorder()
        let (host, room, invite, hostTrust) = try openHost(rec)
        let (_, clientID) = startClient(room, invite, rec, name: "Alex\u{202E}s iPhone\n\nApprove now " + String(repeating: "!", count: 200))
        XCTAssertTrue(spin(3) { if case .confirming? = rec.host, case .showCode? = rec.client { return true }; return false })
        guard case .confirming(let p)? = rec.host, case .showCode(let code)? = rec.client else { return XCTFail() }
        XCTAssertFalse(p.clientName.contains("\u{202E}"))
        XCTAssertFalse(p.clientName.contains("\n"))
        XCTAssertLessThanOrEqual(p.clientName.count, PeerName.maxLength)
        XCTAssertEqual(p.fingerprint, PendingPairing.fingerprint(deviceID: clientID.deviceID))
        host.approvePairing(code: code)
        XCTAssertTrue(spin(3) { hostTrust.peer(clientID.deviceID) != nil })
        XCTAssertEqual(hostTrust.peer(clientID.deviceID)?.name, p.clientName)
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
        // In-memory MAC key: unit tests never touch the real keychain.
        let auth = StateAuthenticator(secrets: InMemoryKeyStore())
        let hosts = TrustStore.hosts(in: dir, authenticator: auth), clients = TrustStore.clients(in: dir, authenticator: auth)
        let b = DeviceIdentity.generate()
        let id = b.deviceID
        hosts.add(TrustedPeer(deviceID: id, ed25519: b.ed25519Public, x25519: b.x25519Public, name: "Mac B", platform: 1))
        XCTAssertNotNil(TrustStore.hosts(in: dir, authenticator: auth).peer(id))
        XCTAssertNil(clients.peer(id), "a Mac we can control must not be able to control us")
        XCTAssertNil(TrustStore.clients(in: dir, authenticator: auth).key(for: id))
    }
}
