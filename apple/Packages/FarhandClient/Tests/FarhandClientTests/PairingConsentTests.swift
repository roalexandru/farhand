import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

/// Link-opened invites wait for the user (security review F-06).
@MainActor
final class PairingConsentTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("consent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SnapshotStore.directory = dir.appendingPathComponent("snapshots", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeDirectory() -> ClientDirectory {
        ClientDirectory(identity: DeviceIdentity.generate(), trust: TrustStore(url: dir.appendingPathComponent("hosts.json")), deviceName: "Phone")
    }

    private func invite(name: String = "Studio Mac") -> (PairingInvite, DeviceIdentity) {
        let id = DeviceIdentity.generate()
        return (PairingInvite(hostDeviceID: id.deviceID, hostEd25519: id.ed25519Public, hostX25519: id.x25519Public,
                              inviteSecret: Data.random(16), hostName: name), id)
    }

    func testLinkIsStagedWithoutStartingPairing() throws {
        let d = makeDirectory()
        let (inv, _) = invite()
        try d.receiveInviteLink(inv.url)
        XCTAssertEqual(d.pendingInvite?.invite, inv)
        XCTAssertEqual(d.pairing, .idle, "no network activity before the user taps Pair")
        XCTAssertTrue(d.trust.all.isEmpty)
        d.declinePendingInvite()
        XCTAssertNil(d.pendingInvite)
        XCTAssertEqual(d.pairing, .idle)
    }

    func testSecondLinkDoesNotReplacePendingOne() throws {
        let d = makeDirectory()
        let (a, _) = invite(), (b, _) = invite(name: "Other")
        try d.receiveInviteLink(a.url)
        try d.receiveInviteLink(a.url) // same link delivered twice (onOpenURL + user activity) is fine
        XCTAssertThrowsError(try d.receiveInviteLink(b.url)) { XCTAssertEqual($0 as? ClientDirectory.InviteLinkError, .busy) }
        XCTAssertEqual(d.pendingInvite?.invite, a)
    }

    /// A tampered or unreadable paired-Macs file fails closed and is surfaced (F-01/F-34).
    func testTrustProblemIsPublished() throws {
        XCTAssertNil(makeDirectory().trustProblem)
        try Data("not a trust file".utf8).write(to: dir.appendingPathComponent("hosts.json"))
        let d = makeDirectory()
        XCTAssertTrue(d.trust.all.isEmpty)
        XCTAssertEqual(d.trustProblem, d.trust.problem?.message)
        XCTAssertNotNil(d.trustProblem)
    }

    /// A scanned or pasted link goes through the same confirmation (fingerprint and
    /// warnings) instead of starting right away.
    func testInAppLinkIsStagedForConfirmation() throws {
        let d = makeDirectory()
        let (inv, _) = invite()
        try d.stageInvite(link: "  " + inv.url.absoluteString + "\n")
        XCTAssertEqual(d.pendingInvite?.invite, inv)
        XCTAssertEqual(d.pairing, .idle, "nothing sent before the user taps Pair")
        // A second in-app scan replaces the staged one (the user asked for it here).
        let (other, _) = invite(name: "Other")
        try d.stageInvite(link: other.url.absoluteString)
        XCTAssertEqual(d.pendingInvite?.invite, other)
        XCTAssertThrowsError(try d.stageInvite(link: "https://evil.example/pair#" + inv.url.fragment!))
    }

    func testOwnFingerprintMatchesHostFormat() {
        let d = makeDirectory()
        XCTAssertEqual(d.ownFingerprint, PendingPairing.fingerprint(deviceID: d.identity.deviceID))
        XCTAssertEqual(d.ownFingerprint.count, 19)   // "xxxx xxxx xxxx xxxx"
    }

    func testMalformedOrForeignLinkIsRejected() {
        let d = makeDirectory()
        let (inv, _) = invite()
        XCTAssertThrowsError(try d.receiveInviteLink(URL(string: "https://evil.example/pair#" + inv.url.fragment!)!))
        XCTAssertThrowsError(try d.receiveInviteLink(URL(string: "https://farhand.pmnotes.ai/pair")!))
        XCTAssertNil(d.pendingInvite)
    }

    func testCancelPairingClearsPendingInvite() throws {
        let d = makeDirectory()
        try d.receiveInviteLink(invite().0.url)
        d.cancelPairing()
        XCTAssertNil(d.pendingInvite)
    }

    func testPendingFlagsLookAlikeAndAlreadyPaired() {
        let (inv, id) = invite(name: "Studio Mac")
        let other = DeviceIdentity.generate()
        let lookAlike = TrustedPeer(deviceID: other.deviceID, ed25519: other.ed25519Public, x25519: other.x25519Public, name: "studio mac", platform: 1)
        let same = TrustedPeer(deviceID: id.deviceID, ed25519: id.ed25519Public, x25519: id.x25519Public, name: "Studio Mac", platform: 1)

        let p1 = ClientDirectory.pending(inv, trusted: [lookAlike])
        XCTAssertTrue(p1.nameCollision)
        XCTAssertFalse(p1.alreadyPaired)

        let p2 = ClientDirectory.pending(inv, trusted: [same])
        XCTAssertFalse(p2.nameCollision, "re-pairing the same Mac isn't a look-alike")
        XCTAssertTrue(p2.alreadyPaired)
    }

    func testFingerprintFormat() {
        let fp = ClientDirectory.fingerprint(Data(repeating: 1, count: 32))
        XCTAssertEqual(fp.count, 19)
        XCTAssertEqual(fp.split(separator: " ").count, 4)
        XCTAssertNotEqual(fp, ClientDirectory.fingerprint(Data(repeating: 2, count: 32)))
    }

    func testConfirmCodeWithoutActivePairingIsIgnored() {
        let d = makeDirectory()
        d.confirmPairingCode()
        XCTAssertFalse(d.codeConfirmed)
    }
}
