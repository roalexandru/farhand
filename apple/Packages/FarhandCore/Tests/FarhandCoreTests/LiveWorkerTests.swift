import Foundation
import XCTest
@preconcurrency import WebRTC
@testable import FarhandCore

/// End-to-end against a real Worker (wrangler dev or deployed):
/// auth → host room → QR pairing with SAS → signed session with video and input → revoke.
/// Run: (cd worker && npx wrangler dev) then
///   FARHAND_WORKER_URL=http://127.0.0.1:8787/api/v1 swift test --filter LiveWorkerTests
final class LiveWorkerTests: XCTestCase {
    final class PairRec: ClientPairingDelegate, @unchecked Sendable {
        let lock = NSLock()
        var phases: [ClientPairingPhase] = []
        func pairing(_ p: ClientPairing, didChange phase: ClientPairingPhase) { lock.lock(); phases.append(phase); lock.unlock() }
        var last: ClientPairingPhase? { lock.lock(); defer { lock.unlock() }; return phases.last }
    }

    final class HostRec: HostServiceDelegate, @unchecked Sendable {
        let lock = NSLock()
        var pairing: HostPairingPhase = .closed
        var session: HostSessionPhase = .idle
        var signaling: SignalingState = .idle
        func hostService(_ s: HostService, sessionDidChange p: HostSessionPhase) { lock.lock(); session = p; lock.unlock() }
        func hostService(_ s: HostService, pairingDidChange p: HostPairingPhase) { lock.lock(); pairing = p; lock.unlock() }
        func hostService(_ s: HostService, signalingDidChange st: SignalingState) { lock.lock(); signaling = st; lock.unlock() }
        func hostService(_ s: HostService, rejected e: PeerMessageError, from d: String) {}
        func get<T>(_ k: KeyPath<HostRec, T>) -> T { lock.lock(); defer { lock.unlock() }; return self[keyPath: k] }
    }

    func wait(_ t: TimeInterval, _ what: String, _ cond: () -> Bool) throws {
        let end = Date().addingTimeInterval(t)
        while Date() < end {
            if cond() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTFail("timed out: \(what)")
        throw XCTSkip("stopping after timeout")
    }

    func testPairConnectStreamRevokeAgainstWorker() throws {
        guard let base = ProcessInfo.processInfo.environment["FARHAND_WORKER_URL"], let baseURL = URL(string: base) else {
            throw XCTSkip("set FARHAND_WORKER_URL to run against a Worker")
        }
        signal(SIGPIPE, SIG_IGN)
        let forceRelay = ProcessInfo.processInfo.environment["FARHAND_FORCE_RELAY"] == "1"
        // Relay needs the real network stack to reach the TURN server.
        WebRTCEngine.useLoopbackAdapter = !forceRelay && ProcessInfo.processInfo.environment["FARHAND_LAN_TESTS"] != "1"
        let tmp = FileManager.default.temporaryDirectory
        let hostIdentity = DeviceIdentity.generate(), clientIdentity = DeviceIdentity.generate()
        let hostAPI = APIClient(baseURL: baseURL, identity: hostIdentity, deviceName: { "Test Mac" })
        let clientAPI = APIClient(baseURL: baseURL, identity: clientIdentity, deviceName: { "Test iPhone" })

        // Host joins its room.
        let hostTrust = TrustStore(url: tmp.appendingPathComponent("live-h-\(UUID()).json"))
        let media = FakeMedia()
        let host = HostService(identity: hostIdentity, trust: hostTrust, transport: SignalingClient(hostID: hostIdentity.deviceID, api: hostAPI),
                               api: hostAPI, hostName: "Test Mac") { try await hostAPI.iceConfig() }
        let hrec = HostRec()
        host.media = media
        host.delegate = hrec
        host.delegateQueue = DispatchQueue(label: "live.host")
        host.apiBaseForInvites = base
        host.start()
        try wait(5, "host connected") { if case .connected = hrec.get(\.signaling) { true } else { false } }

        // QR pairing.
        let t0 = Date()
        host.openPairing()
        try wait(3, "invite") { if case .showingCode = hrec.get(\.pairing) { true } else { false } }
        guard case .showingCode(let invite0, _) = hrec.get(\.pairing) else { return XCTFail("no invite") }
        let invite = try PairingInvite(url: invite0.url) // round-trip through the QR URL
        XCTAssertEqual(invite.apiBase, base)
        let clientTrust = TrustStore(url: tmp.appendingPathComponent("live-c-\(UUID()).json"))
        let prec = PairRec()
        let pairing = ClientPairing(invite: invite, identity: clientIdentity, trust: clientTrust,
                                    transport: SignalingClient(hostID: invite.hostDeviceID, api: clientAPI), deviceName: "Test iPhone")
        pairing.delegate = prec
        pairing.delegateQueue = DispatchQueue(label: "live.pair")
        pairing.start()
        try wait(10, "SAS on both sides") {
            if case .showCode = prec.last, case .confirming = hrec.get(\.pairing) { true } else { false }
        }
        guard case .showCode(let clientSAS) = prec.last, case .confirming = hrec.get(\.pairing) else { return }
        // Approval requires the code shown on the client; a mismatch would leave the host confirming.
        host.approvePairing(code: clientSAS)
        try wait(10, "paired") { if case .paired = prec.last { true } else { false } }
        let pairMs = Date().timeIntervalSince(t0) * 1000
        print("METRIC worker pairing_protocol_ms=\(Int(pairMs))")
        XCTAssertNotNil(hostTrust.peer(clientIdentity.deviceID))
        let hostPeer = try XCTUnwrap(clientTrust.peer(hostIdentity.deviceID))
        XCTAssertEqual(hostPeer.apiBase, base)
        let hosts = try runBlocking { try await clientAPI.hosts() }
        XCTAssertTrue(hosts.contains { $0.deviceID == hostIdentity.deviceID && $0.online })

        // Signed session over the Worker room.
        let client = ClientSession(host: hostPeer, identity: clientIdentity,
                                   transport: SignalingClient(hostID: hostIdentity.deviceID, api: clientAPI)) { try await clientAPI.iceConfig() }
        let crec = ClientRecorder()
        crec.session = client
        client.delegate = crec
        client.delegateQueue = DispatchQueue(label: "live.client")
        client.options.forceRelay = forceRelay
        client.connect()
        try wait(forceRelay ? 15 : 8, "first frame") { crec.counter.frames > 0 }
        try wait(2, "timing") { client.timings.firstFrame != nil }
        let first = try XCTUnwrap(client.timings.firstFrameMs)
        print("METRIC worker first_frame_ms=\(Int(first))")
        XCTAssertLessThan(first, forceRelay ? 3000 : 2000)
        if forceRelay {
            try wait(5, "relayed path in stats") { crec.lastStats.path == .relayed }
            let st = crec.lastStats
            print("METRIC worker relay path=\(st.path.rawValue) local=\(st.localCandidateType) remote=\(st.remoteCandidateType)")
        }
        client.send(Channel.key(usage: 0x04, down: true, modifiers: 0))
        client.send(Channel.key(usage: 0x04, down: false, modifiers: 0))
        try wait(3, "input at host") { media.inputCount >= 2 }

        // Revoke: live session ends, reconnect refused by the server.
        try runBlocking { try await host.revoke(clientIdentity.deviceID) }
        try wait(3, "session ended by revoke") {
            if case .ended = crec.phase { true } else if case .failed = crec.phase { true } else { false }
        }
        let hosts2 = try runBlocking { try await clientAPI.hosts() }
        XCTAssertFalse(hosts2.contains { $0.deviceID == hostIdentity.deviceID }, "revoked client no longer sees the host")
        client.end()
        host.stop()
    }

    func runBlocking<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let box = ResultBox<T>()
        Task { do { box.set(.success(try await body())) } catch { box.set(.failure(error)) } }
        let end = Date().addingTimeInterval(10)
        while box.get() == nil, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard let r = box.get() else { throw URLError(.timedOut) }
        return try r.get()
    }
}

final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<T, Error>?
    func set(_ v: Result<T, Error>) { lock.lock(); value = v; lock.unlock() }
    func get() -> Result<T, Error>? { lock.lock(); defer { lock.unlock() }; return value }
}
