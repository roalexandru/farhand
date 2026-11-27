import Foundation
import XCTest
@testable import FarhandCore

/// Strict invite-link parsing (security review F-04, F-06).
final class PairingInviteLinkTests: XCTestCase {
    private func invite(name: String = "Studio Mac") -> PairingInvite {
        let id = DeviceIdentity.generate()
        return PairingInvite(hostDeviceID: id.deviceID, hostEd25519: id.ed25519Public, hostX25519: id.x25519Public,
                             inviteSecret: Data.random(16), hostName: name)
    }

    /// Same fragment, different prefix.
    private func relink(_ inv: PairingInvite, _ prefix: String) -> URL {
        URL(string: prefix + "#" + inv.url.fragment!)!
    }

    func testOfficialHTTPSLinkParses() throws {
        let inv = invite()
        XCTAssertEqual(try PairingInvite(url: inv.url, allowDevScheme: false), inv)
        XCTAssertEqual(try PairingInvite(url: relink(inv, "https://FARHAND.pmnotes.ai/pair/"), allowDevScheme: false), inv)
    }

    func testOtherOriginsAndPathsAreRejected() {
        let inv = invite()
        for prefix in ["http://farhand.pmnotes.ai/pair", "https://evil.example/pair", "https://farhand.pmnotes.ai.evil.example/pair",
                       "https://farhand.pmnotes.ai/other", "https://farhand.pmnotes.ai/pair/x", "https://farhand.pmnotes.ai:8443/pair",
                       "https://user:pw@farhand.pmnotes.ai/pair", "https://farhand.pmnotes.ai/pair?x=1", "evil://pair",
                       "farhand://other"] {
            XCTAssertThrowsError(try PairingInvite(url: relink(inv, prefix), allowDevScheme: true), prefix)
        }
    }

    /// Any app can register farhand://, so release builds never accept it.
    func testCustomSchemeOnlyInDevBuilds() throws {
        let inv = invite()
        let url = relink(inv, "farhand://pair")
        XCTAssertThrowsError(try PairingInvite(url: url, allowDevScheme: false))
        XCTAssertEqual(try PairingInvite(url: url, allowDevScheme: true), inv)
    }

    func testDuplicateParameterIsRejected() {
        let inv = invite()
        let url = URL(string: inv.url.absoluteString + "&n=Other")!
        XCTAssertThrowsError(try PairingInvite(url: url, allowDevScheme: false))
    }

    func testOversizedFragmentIsRejected() {
        let inv = invite()
        let url = URL(string: inv.url.absoluteString + "&pad=" + String(repeating: "a", count: 4000))!
        XCTAssertThrowsError(try PairingInvite(url: url, allowDevScheme: false))
    }

    func testHostNameIsSanitized() throws {
        let parsed = try PairingInvite(url: invite(name: "Alex\u{202E}s\ncaM  " + String(repeating: "x", count: 100)).url, allowDevScheme: false)
        XCTAssertFalse(parsed.hostName.unicodeScalars.contains("\u{202E}"))
        XCTAssertFalse(parsed.hostName.contains("\n"))
        XCTAssertLessThanOrEqual(parsed.hostName.count, PairingInvite.maxNameLength)
        XCTAssertTrue(parsed.hostName.hasPrefix("Alexs caM x"))
        XCTAssertEqual(PairingInvite.sanitizedName(" \u{200F} "), "Mac")
    }
}

/// Fake transport: records what the client sends; the test plays the host.
private final class FakeTransport: SignalingTransport {
    var windowToken: Data?
    weak var transportDelegate: SignalingTransportDelegate?
    var state: SignalingState = .idle
    private let lock = NSLock()
    private var _sent: [FHSignalingFrame] = []
    var sent: [FHSignalingFrame] { lock.lock(); defer { lock.unlock() }; return _sent }

    func start() {
        state = .connected(role: .pairingGuest)
        transportDelegate?.transport(self, didChange: state)
    }
    func stop() { state = .closed }
    func reconnectNow() {}
    func send(_ frame: FHSignalingFrame) { lock.lock(); _sent.append(frame); lock.unlock() }

    func deliver(_ message: FHPairingMessage, from deviceID: String) {
        var f = FHSignalingFrame()
        var r = FHPairingRelay()
        r.fromDeviceID = deviceID
        r.message = message
        f.pairing = r
        transportDelegate?.transport(self, didReceive: f)
    }

    func kick() {
        var f = FHSignalingFrame()
        f.kick = FHKick()
        transportDelegate?.transport(self, didReceive: f)
    }
}

/// Client-side consent before anything is trusted (security review F-06).
final class ClientPairingConsentTests: XCTestCase {
    private var host: DeviceIdentity!
    private var client: DeviceIdentity!
    private var trust: TrustStore!
    private var transport: FakeTransport!
    private var rec: PairingRecorder!

    override func setUp() {
        host = DeviceIdentity.generate()
        client = DeviceIdentity.generate()
        trust = TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json"))
        transport = FakeTransport()
        rec = PairingRecorder()
    }

    private func spin(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return cond()
    }

    /// Runs the protocol up to the code screen; returns the pairing.
    private func pairingAtCode(requireConfirmation: Bool) throws -> ClientPairing {
        let invite = PairingInvite(hostDeviceID: host.deviceID, hostEd25519: host.ed25519Public, hostX25519: host.x25519Public,
                                   inviteSecret: Data.random(16), hostName: "Studio Mac")
        let p = ClientPairing(invite: invite, identity: client, trust: trust, transport: transport, deviceName: "Phone")
        p.requireCodeConfirmation = requireConfirmation
        p.delegate = rec
        p.delegateQueue = DispatchQueue(label: "c")
        p.start()
        XCTAssertTrue(spin(2) { !transport.sent.isEmpty }, "request sent")
        var body = FHPairChallengeBody()
        body.hostDeviceID = host.deviceID
        body.clientDeviceID = client.deviceID
        body.hostNonce = Data.random(16)
        var m = FHPairingMessage()
        m.challenge = try PairingCrypto.signChallenge(body, identity: host)
        transport.deliver(m, from: host.deviceID)
        XCTAssertTrue(spin(2) { if case .showCode? = rec.client { return true }; return false })
        return p
    }

    private func deliverApproval(name: String = "Studio Mac") throws {
        var body = FHPairResultBody()
        body.hostDeviceID = host.deviceID
        body.clientDeviceID = client.deviceID
        body.approved = true
        body.hostName = name
        var m = FHPairingMessage()
        m.result = try PairingCrypto.signResult(body, identity: host)
        transport.deliver(m, from: host.deviceID)
    }

    func testWithoutConfirmationRequirementApprovalTrusts() throws {
        _ = try pairingAtCode(requireConfirmation: false)
        try deliverApproval()
        XCTAssertTrue(spin(2) { if case .paired? = rec.client { return true }; return false })
        XCTAssertNotNil(trust.peer(host.deviceID))
    }

    func testHostApprovalAloneDoesNotTrust() throws {
        let p = try pairingAtCode(requireConfirmation: true)
        try deliverApproval()
        transport.kick() // the server closes the pairing window after approval
        _ = spin(0.3) { false }
        XCTAssertNil(trust.peer(host.deviceID), "nothing trusted until the user confirms the code")
        if case .showCode? = rec.client {} else { XCTFail("still waiting for the user, got \(String(describing: rec.client))") }
        p.confirmCode()
        XCTAssertTrue(spin(2) { if case .paired? = rec.client { return true }; return false })
        XCTAssertEqual(trust.peer(host.deviceID)?.name, "Studio Mac")
    }

    func testConfirmBeforeApprovalTrustsOnApproval() throws {
        let p = try pairingAtCode(requireConfirmation: true)
        p.confirmCode()
        _ = spin(0.1) { false }
        XCTAssertNil(trust.peer(host.deviceID))
        try deliverApproval(name: "Evil\u{202E}Mac")
        XCTAssertTrue(spin(2) { if case .paired? = rec.client { return true }; return false })
        // The signed result's name is ignored: the entry keeps the name the user saw in the link.
        XCTAssertEqual(trust.peer(host.deviceID)?.name, "Studio Mac")
    }

    /// A store that can't save (locked keychain) refuses the peer; the pairing must
    /// then fail instead of reporting success for a Mac that isn't trusted.
    func testUnsavableTrustFailsPairing() throws {
        let secrets = InMemoryKeyStore()
        secrets.failure = .keychain(-25308) // errSecInteractionNotAllowed
        trust = TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json"),
                           authenticator: StateAuthenticator(secrets: secrets))
        _ = try pairingAtCode(requireConfirmation: false)
        try deliverApproval()
        XCTAssertTrue(spin(2) { if case .failed? = rec.client { return true }; return false })
        XCTAssertNil(trust.peer(host.deviceID))
    }

    func testCancelAfterApprovalTrustsNothing() throws {
        let p = try pairingAtCode(requireConfirmation: true)
        try deliverApproval()
        _ = spin(0.1) { false }
        p.cancel()
        p.confirmCode() // too late: ignored once cancelled
        XCTAssertTrue(spin(2) { rec.client == .idle })
        _ = spin(0.2) { false }
        XCTAssertNil(trust.peer(host.deviceID))
    }
}
