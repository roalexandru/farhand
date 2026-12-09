@testable import FarhandClient
import FarhandCore
import XCTest

final class MacPreferencesTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: "MacPreferencesTests-\(UUID().uuidString)")
    }

    func testNamesAreCleanedAndTheMacsOwnNameClearsIt() {
        MacPreferences.setName("  Studio\n Mac\u{7}  ", macName: "Alexandru's Mac mini", hostID: "h", defaults: defaults)
        XCTAssertEqual(MacPreferences.name(hostID: "h", defaults: defaults), "Studio Mac")
        MacPreferences.setName(String(repeating: "x", count: 200), macName: "M", hostID: "h", defaults: defaults)
        XCTAssertEqual(MacPreferences.name(hostID: "h", defaults: defaults)?.count, MacPreferences.maxNameLength)
        MacPreferences.setName("   ", macName: "M", hostID: "h", defaults: defaults)
        XCTAssertNil(MacPreferences.name(hostID: "h", defaults: defaults))
        MacPreferences.setName("M", macName: "M", hostID: "h", defaults: defaults)
        XCTAssertNil(MacPreferences.name(hostID: "h", defaults: defaults), "the Mac's own name is not stored")
    }

    func testRowsShowTheChosenNameAndKeepTheMacsOwn() {
        let peer = TrustedPeer(deviceID: "abc", ed25519: Data(count: 32), x25519: Data(count: 32), name: "ALEXANDRU-ROMAN-CQL02F", platform: 1)
        MacPreferences.setName("Work MacBook", macName: peer.name, hostID: "abc", defaults: defaults)
        let rows = ClientDirectory.named([ClientDirectory.HostRow(peer: peer)], defaults: defaults)
        XCTAssertEqual(rows[0].peer.name, "Work MacBook")
        XCTAssertEqual(rows[0].macName, "ALEXANDRU-ROMAN-CQL02F")
    }

    func testQualityAndForget() {
        XCTAssertEqual(MacPreferences.quality(hostID: "h", defaults: defaults), .auto)
        MacPreferences.setQuality(.low, hostID: "h", defaults: defaults)
        XCTAssertEqual(MacPreferences.quality(hostID: "h", defaults: defaults), .low)
        MacPreferences.setName("N", macName: "M", hostID: "h", defaults: defaults)
        ResolutionChoice.fit.save(hostID: "h", defaults: defaults)
        PrivacyChoice.save(.opaque, hostID: "h", defaults: defaults)
        MacPreferences.forget(hostID: "h", defaults: defaults)
        XCTAssertEqual(MacPreferences.quality(hostID: "h", defaults: defaults), .auto)
        XCTAssertNil(MacPreferences.name(hostID: "h", defaults: defaults))
        XCTAssertEqual(ResolutionChoice.load(hostID: "h", defaults: defaults), .host)
        XCTAssertEqual(PrivacyChoice.load(hostID: "h", defaults: defaults), .off)
    }
}

final class MacOptionsTests: XCTestCase {
    private var defaults: UserDefaults!
    override func setUp() { defaults = UserDefaults(suiteName: "MacOptionsTests-\(UUID().uuidString)") }

    func testOptionsFollowTheGlobalSettingUntilSetForThisMac() {
        XCTAssertNil(MacPreferences.option(.forceRelay, hostID: "h", defaults: defaults))
        XCTAssertTrue(MacPreferences.resolved(.forceRelay, hostID: "h", global: true, defaults: defaults))
        MacPreferences.setOption(.forceRelay, false, hostID: "h", defaults: defaults)
        XCTAssertFalse(MacPreferences.resolved(.forceRelay, hostID: "h", global: true, defaults: defaults))
        XCTAssertTrue(MacPreferences.resolved(.forceRelay, hostID: "other", global: true, defaults: defaults), "other Macs unchanged")
        MacPreferences.setOption(.forceRelay, nil, hostID: "h", defaults: defaults)
        XCTAssertNil(MacPreferences.option(.forceRelay, hostID: "h", defaults: defaults))
    }

    func testTapAndDisconnectAndForget() {
        XCTAssertFalse(MacPreferences.tapOpensTerminal(hostID: "h", defaults: defaults))
        XCTAssertEqual(MacPreferences.onDisconnect(hostID: "h", defaults: defaults), .ask)
        MacPreferences.setTapOpensTerminal(true, hostID: "h", defaults: defaults)
        MacPreferences.setOnDisconnect(.reconnect, hostID: "h", defaults: defaults)
        for o in MacPreferences.Option.allCases { MacPreferences.setOption(o, true, hostID: "h", defaults: defaults) }
        XCTAssertTrue(MacPreferences.tapOpensTerminal(hostID: "h", defaults: defaults))
        XCTAssertEqual(MacPreferences.onDisconnect(hostID: "h", defaults: defaults), .reconnect)
        MacPreferences.forget(hostID: "h", defaults: defaults)
        XCTAssertFalse(MacPreferences.tapOpensTerminal(hostID: "h", defaults: defaults))
        XCTAssertEqual(MacPreferences.onDisconnect(hostID: "h", defaults: defaults), .ask)
        for o in MacPreferences.Option.allCases { XCTAssertNil(MacPreferences.option(o, hostID: "h", defaults: defaults)) }
    }

    func testOnlyUnexpectedEndsReconnectAndAttemptsAreBounded() {
        XCTAssertTrue(ReconnectPolicy.isUnexpected(.error))
        XCTAssertTrue(ReconnectPolicy.isUnexpected(nil))
        for r: FHEndReason in [.user, .hotkey, .revoked, .hostPaused, .replaced] { XCTAssertFalse(ReconnectPolicy.isUnexpected(r), "\(r)") }
        XCTAssertNotNil(ReconnectPolicy.delay(attempt: 0))
        XCTAssertNil(ReconnectPolicy.delay(attempt: ReconnectPolicy.delays.count))
    }
}

/// Does nothing: sessions built on it never connect.
private final class SilentTransport: SignalingTransport {
    weak var transportDelegate: SignalingTransportDelegate?
    var state: SignalingState { .idle }
    var windowToken: Data?
    func start() {}
    func stop() {}
    func reconnectNow() {}
    func send(_ frame: FHSignalingFrame) {}
}

@MainActor
final class DisconnectBehaviorTests: XCTestCase {
    private func model(_ behavior: DisconnectBehavior, made: @escaping () -> Void) throws -> RemoteSessionModel {
        let identity = try DeviceIdentity.loadOrCreate(store: InMemoryKeyStore())
        let host = TrustedPeer(deviceID: String(repeating: "a", count: 32), ed25519: Data(count: 32), x25519: Data(count: 32), name: "Mac", platform: 1)
        let m = RemoteSessionModel(host: host) {
            made()
            return ClientSession(host: host, identity: identity, transport: SilentTransport()) { throw CancellationError() }
        }
        m.onDisconnect = behavior
        return m
    }

    func testReconnectStartsANewSessionAfterAnErrorButNotAfterAUserEnd() async throws {
        var sessions = 0
        let m = try model(.reconnect) { sessions += 1 }
        m.start()
        XCTAssertEqual(sessions, 1)
        m.handlePhase(.ended(.user))
        XCTAssertFalse(m.reconnectPending, "ended on purpose: stays ended")
        m.handlePhase(.ended(.error))
        XCTAssertTrue(m.reconnectPending)
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(sessions, 2, "a fresh session after the first delay")
        m.end()
    }

    func testCloseAsksTheScreenToGoAndAskDoesNothing() throws {
        let close = try model(.close) {}
        close.start()
        close.handlePhase(.failed("Couldn't reach the Mac"))
        XCTAssertTrue(close.wantsClose)
        let ask = try model(.ask) {}
        ask.start()
        ask.handlePhase(.ended(.error))
        XCTAssertFalse(ask.wantsClose)
        XCTAssertFalse(ask.reconnectPending)
    }

    func testRestartOnlyFromAnEndedSession() throws {
        var sessions = 0
        let m = try model(.ask) { sessions += 1 }
        m.start()
        m.restart()
        XCTAssertEqual(sessions, 1, "still connecting: no restart")
        m.handlePhase(.ended(.error))
        m.restart()
        XCTAssertEqual(sessions, 2)
        m.end()
    }
}

final class AfterSessionPreferenceTests: XCTestCase {
    private var defaults: UserDefaults!
    override func setUp() { defaults = UserDefaults(suiteName: "AfterSessionTests-\(UUID().uuidString)") }

    /// Per Mac, else this device's general choice, else put back; Forget drops it.
    func testChoiceFallsBackAndIsForgotten() {
        let id = "0123456789abcdef0123456789abcdef"
        XCTAssertEqual(MacPreferences.afterSession(hostID: id, defaults: defaults), .restore)
        defaults.set(FHAfterSession.lock.rawValue, forKey: MacPreferences.globalAfterSessionKey)
        XCTAssertEqual(MacPreferences.afterSession(hostID: id, defaults: defaults), .lock)
        MacPreferences.setAfterSession(.leave, hostID: id, defaults: defaults)
        XCTAssertEqual(MacPreferences.afterSession(hostID: id, defaults: defaults), .leave)
        MacPreferences.forget(hostID: id, defaults: defaults)
        XCTAssertEqual(MacPreferences.afterSession(hostID: id, defaults: defaults), .lock)
    }

    /// What the Mac said: honours with or without leave, older, or nothing to go by.
    func testHostSupportFromFeatures() {
        let id = "host"
        XCTAssertEqual(MacPreferences.hostSupport(hostID: id, defaults: defaults), .unknown)
        var f = FHHostFeatures()
        MacPreferences.noteHostFeatures(f, hostID: id, defaults: defaults)   // terminal session: says nothing
        XCTAssertEqual(MacPreferences.hostSupport(hostID: id, defaults: defaults), .unknown)
        f.unlock = true
        MacPreferences.noteHostFeatures(f, hostID: id, defaults: defaults)
        XCTAssertEqual(MacPreferences.hostSupport(hostID: id, defaults: defaults), .unsupported)
        f.afterSession = true
        MacPreferences.noteHostFeatures(f, hostID: id, defaults: defaults)
        XCTAssertEqual(MacPreferences.hostSupport(hostID: id, defaults: defaults), .noLeave)
        f.afterSessionLeave = true
        MacPreferences.noteHostFeatures(f, hostID: id, defaults: defaults)
        XCTAssertEqual(MacPreferences.hostSupport(hostID: id, defaults: defaults), .allowsLeave)
    }
}
