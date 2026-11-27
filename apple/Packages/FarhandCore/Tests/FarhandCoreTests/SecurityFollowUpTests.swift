import CryptoKit
import Foundation
import Security
import XCTest
@testable import FarhandCore

/// Follow-ups from the verification of the security fixes: pairing window token,
/// invite lifetime and rotation, dismiss-reopen race, stored host name, offer
/// throttling, revoke persistence, rollback protection and keychain item checks.
final class PairingFollowUpTests: XCTestCase {
    private let flow = PairingFlowTests()

    private func spin(_ t: TimeInterval, _ c: () -> Bool) -> Bool { flow.spin(t, c) }

    func testWindowTokenIsDomainSeparatedHashOfSecret() {
        let secret = Data((0..<16).map { UInt8($0) })
        let invite = PairingInvite(hostDeviceID: "h", hostEd25519: Data(count: 32), hostX25519: Data(count: 32), inviteSecret: secret, hostName: "Mac")
        var input = Data("farhand/v1/pairing-window".utf8)
        input.append(0)
        input.append(secret)
        XCTAssertEqual(invite.windowToken, Data(SHA256.hash(data: input).prefix(16)))
        XCTAssertEqual(invite.windowToken.count, 16)
        XCTAssertNotEqual(PairingInvite.windowToken(for: Data.random(16)), invite.windowToken)
    }

    /// F-09/F-24: a device that doesn't hold the invite can't even join as a guest.
    func testRoomRefusesGuestWithoutWindowToken() throws {
        let rec = PairingRecorder()
        let (_, room, invite, _) = try flow.openHost(rec)
        let stranger = room.endpoint(deviceID: DeviceIdentity.generate().deviceID)
        let probe = StateProbe()
        stranger.transportDelegate = probe
        stranger.start()
        XCTAssertTrue(spin(1) { probe.last == .rejected("not_paired") })

        let holder = room.endpoint(deviceID: DeviceIdentity.generate().deviceID)
        holder.windowToken = invite.windowToken
        let probe2 = StateProbe()
        holder.transportDelegate = probe2
        holder.start()
        XCTAssertTrue(spin(1) { probe2.last == .connected(role: .pairingGuest) })
    }

    func testInviteLifetimeIsShort() throws {
        let rec = PairingRecorder()
        _ = try flow.openHost(rec)
        guard case .showingCode(_, let expires)? = rec.host else { return XCTFail() }
        XCTAssertLessThanOrEqual(expires.timeIntervalSinceNow, 121)
        XCTAssertEqual(HostService.inviteTTLSeconds, 120)
    }

    func testExpiredInviteFailsVisiblyAndClosesWindow() throws {
        let saved = HostService.inviteTTLSeconds
        HostService.inviteTTLSeconds = 1
        defer { HostService.inviteTTLSeconds = saved }
        let rec = PairingRecorder()
        let (host, room, _, _) = try flow.openHost(rec)
        XCTAssertTrue(spin(3) { if case .failed(let m)? = rec.host { return m.contains("expired") }; return false })
        XCTAssertFalse(room.pairingWindowOpen)
        withExtendedLifetime(host) {}
    }

    /// A request near the end of the invite's life still gets time to type the code.
    func testPendingConfirmationOutlivesInvite() throws {
        let savedInvite = HostService.inviteTTLSeconds, savedConfirm = HostService.confirmationTTLSeconds
        HostService.inviteTTLSeconds = 1
        HostService.confirmationTTLSeconds = 4
        defer { HostService.inviteTTLSeconds = savedInvite; HostService.confirmationTTLSeconds = savedConfirm }
        let rec = PairingRecorder()
        let (host, room, invite, hostTrust) = try flow.openHost(rec)
        let (_, clientID) = flow.startClient(room, invite, rec, name: "Phone")
        XCTAssertTrue(spin(2) { if case .confirming? = rec.host, case .showCode? = rec.client { return true }; return false })
        _ = spin(1.5) { false }   // past the original 1 s
        guard case .confirming? = rec.host, case .showCode(let code)? = rec.client else { return XCTFail("confirmation must still be open") }
        XCTAssertTrue(room.pairingWindowOpen)
        host.approvePairing(code: code)
        XCTAssertTrue(spin(2) { hostTrust.peer(clientID.deviceID) != nil })
    }

    /// Dismissing the pairing window while a request waits must not silently reopen a
    /// fresh invite and server window (reject queued a reopen behind the close).
    func testDismissDuringConfirmationLeavesPairingClosed() throws {
        let rec = PairingRecorder()
        let (host, room, invite, _) = try flow.openHost(rec)
        _ = flow.startClient(room, invite, rec, name: "Phone")
        XCTAssertTrue(spin(2) { if case .confirming? = rec.host { return true }; return false })
        host.rejectPairing()      // PairingView.onDisappear
        host.closePairing()
        _ = spin(0.5) { false }
        XCTAssertEqual(rec.host, .closed)
        XCTAssertFalse(room.pairingWindowOpen)
    }

    func testRejectAloneShowsAFreshInvite() throws {
        let rec = PairingRecorder()
        let (host, room, invite, _) = try flow.openHost(rec)
        _ = flow.startClient(room, invite, rec, name: "Phone")
        XCTAssertTrue(spin(2) { if case .confirming? = rec.host { return true }; return false })
        host.rejectPairing()
        XCTAssertTrue(spin(1) { if case .showingCode(let i, _)? = rec.host { return i.inviteSecret != invite.inviteSecret }; return false })
        XCTAssertTrue(room.pairingWindowOpen)
    }

    /// F-04: "Copy link" rotates the secret; the old QR (and its window token) stop working.
    func testRotateInviteReplacesSecretAndToken() throws {
        let rec = PairingRecorder()
        let (host, room, old, _) = try flow.openHost(rec)
        let got = expectation(description: "rotated")
        nonisolated(unsafe) var rotated: PairingInvite?
        host.rotateInvite { rotated = $0; got.fulfill() }
        wait(for: [got], timeout: 2)
        let new = try XCTUnwrap(rotated)
        XCTAssertNotEqual(new.inviteSecret, old.inviteSecret)
        XCTAssertEqual(room.windowToken, new.windowToken)
        XCTAssertTrue(spin(1) { if case .showingCode(let i, _)? = rec.host { return i == new }; return false })
    }

    /// The trusted entry keeps the name the user saw in the link, not the signed result's.
    func testClientStoresInviteNameNotResultName() throws {
        let rec = PairingRecorder()
        let (host, room, invite, _) = try flow.openHost(rec)
        host.hostName = "Alex's MacBook"   // a hostile host changes its story after the QR
        let clientTrust = flow.trust()
        let id = DeviceIdentity.generate()
        let p = ClientPairing(invite: invite, identity: id, trust: clientTrust, transport: room.endpoint(deviceID: id.deviceID), deviceName: "Phone")
        p.delegate = rec
        p.delegateQueue = DispatchQueue(label: "c")
        p.start()
        XCTAssertTrue(spin(2) { if case .showCode? = rec.client { return true }; return false })
        guard case .showCode(let code)? = rec.client else { return XCTFail() }
        host.approvePairing(code: code)
        XCTAssertTrue(spin(2) { clientTrust.peer(invite.hostDeviceID) != nil })
        XCTAssertEqual(clientTrust.peer(invite.hostDeviceID)?.name, invite.hostName)
    }

    func testRevokeThatCannotBeSavedThrowsAndIsReappliedLater() async throws {
        let secrets = InMemoryKeyStore()
        let counters = InMemoryStateCounters()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json")
        let store = TrustStore(url: url, authenticator: StateAuthenticator(secrets: secrets, counters: counters))
        let c = DeviceIdentity.generate()
        XCTAssertTrue(store.add(TrustedPeer(deviceID: c.deviceID, ed25519: c.ed25519Public, x25519: c.x25519Public, name: "Phone", platform: 2)))
        let room = InMemoryRoom(hostID: DeviceIdentity.generate().deviceID)
        let host = HostService(identity: DeviceIdentity.generate(), trust: store, transport: room.endpoint(deviceID: "h"), api: nil,
                               hostName: "Mac", iceProvider: { IceConfig(servers: [], forceRelay: false) })
        // Writes fail from here on (the MAC key is cached, so fail the counter store).
        let counter = try XCTUnwrap(counters.store(for: url) as? InMemoryKeyStore)
        counter.failure = .keychain(errSecInteractionNotAllowed)
        do {
            try await host.revoke(c.deviceID)
            XCTFail("expected revokeNotSaved")
        } catch let e as HostServiceError {
            XCTAssertEqual(e, .revokeNotSaved)
        }
        XCTAssertNil(store.peer(c.deviceID), "removed in memory regardless")
        XCTAssertTrue(store.hasUnsavedChanges)
        counter.failure = nil
        store.reload()   // re-reads the old file, then re-applies the removal
        XCTAssertNil(store.peer(c.deviceID))
        XCTAssertFalse(store.hasUnsavedChanges)
        XCTAssertNil(TrustStore(url: url, authenticator: StateAuthenticator(secrets: secrets, counters: counters)).peer(c.deviceID))
    }
}

/// Records a transport's state changes.
private final class StateProbe: SignalingTransportDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [SignalingState] = []
    var last: SignalingState? { lock.withLock { states.last } }
    func transport(_ transport: SignalingTransport, didChange state: SignalingState) { lock.withLock { states.append(state) } }
    func transport(_ transport: SignalingTransport, didReceive frame: FHSignalingFrame) {}
}

final class OfferThrottleTests: XCTestCase {
    func testMinIntervalAndWindowCap() {
        var t = OfferThrottle(window: 60, maxPerWindow: 3, minInterval: 1)
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(t.allow("a", now: t0))
        XCTAssertFalse(t.allow("a", now: t0.addingTimeInterval(0.5)), "too soon after the last one")
        XCTAssertTrue(t.allow("b", now: t0.addingTimeInterval(0.5)), "per peer")
        XCTAssertTrue(t.allow("a", now: t0.addingTimeInterval(2)))
        XCTAssertTrue(t.allow("a", now: t0.addingTimeInterval(4)))
        XCTAssertFalse(t.allow("a", now: t0.addingTimeInterval(6)), "window full")
        XCTAssertTrue(t.allow("a", now: t0.addingTimeInterval(61)), "oldest left the window")
    }
}

/// F-01 rollback protection and unsaved-change handling.
final class TrustStoreRollbackTests: XCTestCase {
    private var dir: URL!
    private let secrets = InMemoryKeyStore()
    private let counters = InMemoryStateCounters()

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("trust-rb-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var url: URL { dir.appendingPathComponent("trusted-clients.json") }
    private func open() -> TrustStore { TrustStore.clients(in: dir, authenticator: StateAuthenticator(secrets: secrets, counters: counters)) }

    private func peer() -> TrustedPeer {
        let id = DeviceIdentity.generate()
        return TrustedPeer(deviceID: id.deviceID, ed25519: id.ed25519Public, x25519: id.x25519Public, name: "Phone", platform: 2)
    }

    func testReplayedOlderFileIsRejected() throws {
        let p = peer()
        let s = open()
        XCTAssertTrue(s.add(p))
        XCTAssertTrue(s.setFlag("host.paused", true))
        let old = try Data(contentsOf: url)          // trusts p, paused
        XCTAssertTrue(s.remove(p.deviceID))           // revoke
        try old.write(to: url)                        // attacker restores the backup
        let r = open()
        XCTAssertEqual(r.problem, .rejected(.rollback))
        XCTAssertNil(r.peer(p.deviceID), "a revoked device doesn't come back")
        XCTAssertTrue(r.add(peer()), "the user can pair again afterwards")
        XCTAssertNil(open().problem)
    }

    func testFileNewerThanCounterIsAcceptedAndCounterCatchesUp() throws {
        let p = peer()
        XCTAssertTrue(open().add(p))
        try counters.store(for: url).save(Data(count: 8))   // counter lagging (failed update)
        let r = open()
        XCTAssertNil(r.problem)
        XCTAssertNotNil(r.peer(p.deviceID))
        XCTAssertGreaterThan(try StateAuthenticator(secrets: secrets, counters: counters).generation(for: url) ?? 0, 0)
    }

    func testDeletedClientListIsReported() throws {
        XCTAssertTrue(open().setFlag("host.paused", true))
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(open().problem, .rejected(.missingFile))
        // The host list (client role) doesn't treat a missing file as tampering.
        XCTAssertNil(TrustStore.hosts(in: dir, authenticator: StateAuthenticator(secrets: secrets, counters: counters)).problem)
    }

    func testUnsavedFlagSurvivesRecovery() throws {
        let s = open()
        XCTAssertTrue(s.setFlag("host.paused", false))
        secrets.failure = .keychain(errSecInteractionNotAllowed)
        let locked = open()   // started while the keychain is locked
        guard case .keyUnavailable = locked.problem else { return XCTFail("expected keyUnavailable") }
        XCTAssertFalse(locked.setFlag("host.paused", true), "can't be saved yet")
        XCTAssertTrue(locked.flag("host.paused"), "but holds in memory")
        XCTAssertFalse(locked.reloadIfKeyUnavailable(), "still locked")
        secrets.failure = nil
        XCTAssertTrue(locked.reloadIfKeyUnavailable())
        XCTAssertTrue(locked.flag("host.paused"), "the pause set while locked isn't undone by the reload")
        XCTAssertTrue(open().flag("host.paused"), "and is now saved")
        XCTAssertFalse(locked.reloadIfKeyUnavailable(), "no-op once healthy")
    }

    func testGenerationCounterEncoding() throws {
        let auth = StateAuthenticator(secrets: secrets, counters: counters)
        try auth.setGeneration(0x0102_0304_0506_0708, for: url)
        XCTAssertEqual(try auth.generation(for: url), 0x0102_0304_0506_0708)
        try counters.store(for: url).save(Data([1, 2, 3]))
        XCTAssertThrowsError(try auth.generation(for: url))
    }
}

#if os(macOS)
/// Release-build login-keychain hardening (verification of F-01/F-02).
final class LegacyKeychainPolicyTests: XCTestCase {
    func testAnyAppReadableItemIsRefused() {
        XCTAssertNotNil(LegacyKeychain.trustProblem(anyAppCanRead: true, partitions: ["teamid:ABC"], teamID: "ABC"))
        XCTAssertNotNil(LegacyKeychain.trustProblem(anyAppCanRead: true, partitions: nil, teamID: nil))
    }

    func testPartitionMustBeOurTeamOnlyInSignedBuilds() {
        XCTAssertNil(LegacyKeychain.trustProblem(anyAppCanRead: false, partitions: ["teamid:ABC"], teamID: "ABC"))
        XCTAssertNil(LegacyKeychain.trustProblem(anyAppCanRead: false, partitions: ["teamid:ABC", "apple:"], teamID: "ABC"))
        XCTAssertNotNil(LegacyKeychain.trustProblem(anyAppCanRead: false, partitions: ["apple:"], teamID: "ABC"))
        XCTAssertNotNil(LegacyKeychain.trustProblem(anyAppCanRead: false, partitions: ["apple-tool:", "apple:"], teamID: "ABC"),
                        "planted with the security tool")
        XCTAssertNotNil(LegacyKeychain.trustProblem(anyAppCanRead: false, partitions: ["teamid:ABC", "teamid:EVIL"], teamID: "ABC"))
        XCTAssertNotNil(LegacyKeychain.trustProblem(anyAppCanRead: false, partitions: nil, teamID: "ABC"))
        XCTAssertNil(LegacyKeychain.trustProblem(anyAppCanRead: false, partitions: ["cdhash:00"], teamID: nil), "unsigned dev build: no team to check")
    }

    func testPartitionListParsesFromHexPlist() throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Partitions": ["teamid:ABC", "apple:"]], format: .xml, options: 0)
        let hex = plist.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(LegacyKeychainShim.partitions(fromHexPlist: hex), ["teamid:ABC", "apple:"])
        XCTAssertNil(LegacyKeychainShim.partitions(fromHexPlist: "zz"))
    }

    /// Queries and adds are pinned to the login keychain, so neither the search list
    /// nor the default keychain can redirect them. (Builds the query only; nothing is
    /// read or written.)
    func testLegacyQueriesArePinnedToLoginKeychain() throws {
        let kc = KeychainKeyStore(service: "ai.pmnotes.farhand.test", account: "x", legacyFallback: true)
        guard kc.backend == .legacy else { throw XCTSkip("process has a keychain entitlement") }
        let query = try kc.base()
        let list = try XCTUnwrap(query[kSecMatchSearchList as String] as? [Any])
        XCTAssertEqual(list.count, 1)
        XCTAssertNil(query[kSecUseKeychain as String])
        let add = try kc.base(forAdd: true)
        XCTAssertNotNil(add[kSecUseKeychain as String])
        XCTAssertNil(add[kSecMatchSearchList as String])
        let login = try LegacyKeychain.api.path(of: try LegacyKeychain.api.loginKeychain())
        XCTAssertTrue(login.hasSuffix("/Library/Keychains/login.keychain-db") || login.hasSuffix("/Library/Keychains/login.keychain"))
    }
}
#endif
