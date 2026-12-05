import Foundation
import Security
import XCTest
@testable import FarhandCore

/// Security review F-01: the trust list (and the flags stored with it) is HMAC
/// authenticated with a key from a `KeyStore`, validated on load, and fails closed
/// and visibly.
final class TrustStoreIntegrityTests: XCTestCase {
    private var dir: URL!
    private var secrets: InMemoryKeyStore!
    /// The rollback counters live next to the key and survive a relaunch with it.
    private var counters: InMemoryStateCounters!
    private var auth: StateAuthenticator!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("trust-int-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        secrets = InMemoryKeyStore()
        counters = InMemoryStateCounters()
        auth = StateAuthenticator(secrets: secrets, counters: counters)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private var url: URL { dir.appendingPathComponent("trusted-clients.json") }
    private var aside: URL { url.appendingPathExtension("rejected") }

    private func peer(_ name: String = "Phone") -> TrustedPeer {
        let id = DeviceIdentity.generate()
        return TrustedPeer(deviceID: id.deviceID, ed25519: id.ed25519Public, x25519: id.x25519Public, name: name, platform: 2)
    }

    /// A store reopened with a *fresh* authenticator over the same keychain (key and
    /// counters), as after a relaunch.
    private func reopen(_ url: URL? = nil) -> TrustStore {
        TrustStore(url: url ?? self.url, authenticator: StateAuthenticator(secrets: secrets, counters: counters))
    }

    private func editPayload(_ change: (inout [String: Any]) -> Void) throws {
        var env = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var payload = try JSONSerialization.jsonObject(with: Data(base64Encoded: env["payload"] as! String)!) as! [String: Any]
        change(&payload)
        env["payload"] = try JSONSerialization.data(withJSONObject: payload).base64EncodedString()
        try JSONSerialization.data(withJSONObject: env).write(to: url)
    }

    func testRoundTripAcrossRelaunch() throws {
        let p = peer()
        let s = TrustStore(url: url, authenticator: auth)
        XCTAssertTrue(s.add(p))
        XCTAssertTrue(s.setFlag("host.paused", true))
        let r = reopen()
        XCTAssertNil(r.problem)
        XCTAssertEqual(r.peer(p.deviceID), p)
        XCTAssertTrue(r.flag("host.paused"))
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(perms?.intValue, 0o600)
    }

    func testAppendedPeerWithoutValidMACIsRejected() throws {
        let s = TrustStore(url: url, authenticator: auth)
        s.add(peer("Real"))
        let attacker = peer("Attacker")
        try editPayload { payload in
            var peers = payload["peers"] as! [[String: Any]]
            let enc = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(attacker)) as! [String: Any]
            peers.append(enc)
            payload["peers"] = peers
        }
        let r = reopen()
        XCTAssertEqual(r.problem, .rejected(.badMAC))
        XCTAssertTrue(r.all.isEmpty, "fail closed: nobody is trusted")
        XCTAssertNil(r.key(for: attacker.deviceID))
        XCTAssertTrue(FileManager.default.fileExists(atPath: aside.path), "evidence kept aside")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// A build with another key (a Debug build sharing the folder) rejects the real list, then
    /// the real build rejects the impostor's list: the first set-aside file must survive.
    func testASecondRejectionKeepsTheFirstSetAsideFile() throws {
        let real = TrustStore(url: url, authenticator: auth)
        real.add(peer("Real phone"))
        let original = try Data(contentsOf: url)

        let other = StateAuthenticator(secrets: InMemoryKeyStore())
        let impostor = TrustStore(url: url, authenticator: other)
        XCTAssertNotNil(impostor.problem)
        impostor.add(peer("Debug"))                       // writes its own list under its key

        let again = reopen()
        XCTAssertEqual(again.problem, .rejected(.badMAC))
        XCTAssertEqual(try Data(contentsOf: aside), original, "the real list is still set aside, untouched")
        let extra = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("trusted-clients.json.rejected-") }
        XCTAssertEqual(extra.count, 1, "the later rejection got its own file")
    }

    func testClearingPauseFlagWithoutMACIsRejected() throws {
        let s = TrustStore(url: url, authenticator: auth)
        s.setFlag("host.paused", true)
        try editPayload { $0["flags"] = ["host.paused": false] }
        let r = reopen()
        XCTAssertEqual(r.problem, .rejected(.badMAC))
        XCTAssertFalse(r.flag("host.paused"))  // caller treats any problem as paused (HostController)
    }

    func testFileFromAnotherStoreIsRejected() throws {
        let hosts = TrustStore(url: dir.appendingPathComponent("trusted-hosts.json"), authenticator: auth)
        hosts.add(peer("Mac we control"))
        try FileManager.default.copyItem(at: dir.appendingPathComponent("trusted-hosts.json"), to: url)
        XCTAssertEqual(reopen().problem, .rejected(.badMAC), "MAC is bound to the file's role")
    }

    func testSignedFileWithMissingKeyIsRejected() throws {
        TrustStore(url: url, authenticator: auth).add(peer())
        try secrets.delete()
        XCTAssertEqual(reopen().problem, .rejected(.missingKey))
    }

    func testKeyErrorFailsClosedWithoutDestroyingFile() throws {
        let p = peer()
        TrustStore(url: url, authenticator: auth).add(p)
        secrets.failure = .keychain(errSecInteractionNotAllowed)
        let r = reopen()
        guard case .keyUnavailable = r.problem else { return XCTFail("expected keyUnavailable, got \(String(describing: r.problem))") }
        XCTAssertTrue(r.all.isEmpty)
        XCTAssertFalse(r.add(peer("New")), "writes refused while the file can't be verified")
        XCTAssertFalse(r.setFlag("host.paused", false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "original file untouched")

        secrets.failure = nil
        r.reload()
        XCTAssertNil(r.problem)
        XCTAssertEqual(r.peer(p.deviceID), p)
    }

    func testMalformedFileFailsClosed() throws {
        try Data("not json".utf8).write(to: url)
        let r = reopen()
        XCTAssertEqual(r.problem, .rejected(.malformed))
        XCTAssertTrue(r.add(peer()), "after rejection the user can pair again")
        XCTAssertNil(reopen().problem)
    }

    func testLegacyUnauthenticatedFile() throws {
        let p = peer()
        try JSONEncoder().encode([p]).write(to: url)
        let r = reopen()
        #if DEBUG
        XCTAssertNil(r.problem)
        XCTAssertEqual(r.peer(p.deviceID), p)
        XCTAssertNil(reopen().problem, "migrated file is now signed")
        #else
        XCTAssertEqual(r.problem, .rejected(.legacyFormat))
        XCTAssertTrue(r.all.isEmpty)
        #endif
    }

    func testValidationRejectsMismatchedIDAndDuplicates() {
        let p = peer()
        var forged = peer()
        forged.deviceID = p.deviceID   // someone else's key under p's id
        XCTAssertNil(TrustStore.validated([forged]))
        XCTAssertNil(TrustStore.validated([p, p]), "duplicates rejected instead of trapping")
        var short = p
        short.x25519 = Data(count: 5)
        XCTAssertNil(TrustStore.validated([short]))
        XCTAssertEqual(TrustStore.validated([p])?.count, 1)
    }

    func testAddRejectsMismatchedBinding() {
        let s = TrustStore(url: url, authenticator: auth)
        var forged = peer()
        forged.deviceID = peer().deviceID
        XCTAssertFalse(s.add(forged))
        XCTAssertTrue(s.all.isEmpty)
    }

    func testStoresSharingAnAuthenticatorCreateOneKey() throws {
        let a = TrustStore(url: url, authenticator: auth)
        let b = TrustStore(url: dir.appendingPathComponent("trusted-hosts.json"), authenticator: auth)
        a.add(peer())
        b.add(peer())
        XCTAssertNil(reopen().problem)
        XCTAssertNil(reopen(dir.appendingPathComponent("trusted-hosts.json")).problem)
        XCTAssertEqual(try secrets.load()?.count, 32)
    }
}
