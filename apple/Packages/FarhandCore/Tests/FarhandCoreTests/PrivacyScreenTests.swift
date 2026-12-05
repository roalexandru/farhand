@testable import FarhandCore
import Foundation
import XCTest

/// Records what the host asked the privacy-screen provider for and answers like the Mac
/// app does (the mode asked for, or `.off` when it can't keep the cover out of the stream).
final class FakePrivacy: HostPrivacyProvider, @unchecked Sendable {
    let lock = NSLock()
    var allowed = true
    var fails = false
    private(set) var calls: [(FHPrivacyScreen, String)] = []

    var privacyScreenAllowed: Bool { lock.withLock { allowed } }

    func setPrivacyScreen(_ mode: FHPrivacyScreen, deviceName: String, done: @escaping @Sendable (FHPrivacyScreen) -> Void) {
        let fail = lock.withLock { calls.append((mode, deviceName)); return fails }
        DispatchQueue.global().async { done(fail ? .off : mode) }
    }

    var modes: [FHPrivacyScreen] { lock.withLock { calls.map(\.0) } }
}

final class PrivacyScreenTests: LoopbackHarness {
    private func features(_ rig: Rig) -> FHHostFeatures? {
        rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .hostFeatures(let f)? = $0.kind { f } else { nil } }.last }
    }

    private func status(_ rig: Rig) -> FHHostStatus? {
        rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .hostStatus(let s)? = $0.kind { s } else { nil } }.last }
    }

    private func live(_ rig: Rig) {
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "channels") { rig.clientRec.channelsAreOpen }
        waitUntil(3, "features") { self.features(rig) != nil }
    }

    func testBuilderAndValidator() {
        let m = Channel.privacyScreen(.frosted)
        XCTAssertEqual(m.setPrivacyScreen.mode, .frosted)
        XCTAssertEqual(ChannelValidator.validate(m), m)
        var unknown = FHChannelMessage()
        unknown.setPrivacyScreen.mode = .UNRECOGNIZED(9)
        XCTAssertNil(ChannelValidator.validate(unknown), "an unknown mode is dropped, not guessed")
        XCTAssertFalse(m.isFileTransfer)
    }

    /// Advertised, shown in the mode asked for and named after the device in control,
    /// reported back in HostStatus, and taken away when the session ends.
    func testCoverFollowsTheSessionAndIsReported() throws {
        let rig = makeRig()
        let privacy = FakePrivacy()
        rig.host.privacy = privacy
        live(rig)
        XCTAssertEqual(features(rig)?.privacyScreen, true)

        rig.client.send(Channel.privacyScreen(.frosted))
        waitUntil(3, "status frosted") { self.status(rig)?.privacyScreen == .frosted }
        XCTAssertEqual(privacy.lock.withLock { privacy.calls.first?.1 }, "Client")

        rig.client.send(Channel.privacyScreen(.opaque))
        waitUntil(3, "status opaque") { self.status(rig)?.privacyScreen == .opaque }

        rig.client.end()
        waitUntil(3, "cover removed at the end") { privacy.modes.last == .off }
        XCTAssertEqual(rig.host.privacyScreenForTests, .off)
    }

    /// The owner's setting wins: not advertised, nothing shown, the client told OFF; and
    /// turning it off mid-session takes the cover away.
    func testOwnerSettingGatesTheCover() throws {
        let rig = makeRig()
        let privacy = FakePrivacy()
        privacy.allowed = false
        rig.host.privacy = privacy
        live(rig)
        XCTAssertEqual(features(rig)?.privacyScreen, false)
        rig.client.send(Channel.privacyScreen(.opaque))
        rig.client.send(Channel.ping(id: 3))
        waitUntil(3, "pong") { rig.clientRec.pongs.contains { $0.id == 3 } }
        XCTAssertEqual(privacy.modes, [], "nothing shown while the owner doesn't allow it")
        XCTAssertEqual(status(rig)?.privacyScreen ?? .off, .off)

        privacy.lock.withLock { privacy.allowed = true }
        rig.host.privacySettingChanged()
        waitUntil(3, "advertised again") { self.features(rig)?.privacyScreen == true }
        rig.client.send(Channel.privacyScreen(.frosted))
        waitUntil(3, "frosted") { self.status(rig)?.privacyScreen == .frosted }

        privacy.lock.withLock { privacy.allowed = false }
        rig.host.privacySettingChanged()
        waitUntil(3, "uncovered when the owner turns it off") { self.status(rig)?.privacyScreen == .off }
        XCTAssertEqual(privacy.modes.last, .off)
        XCTAssertEqual(features(rig)?.privacyScreen, false)
        rig.client.end()
    }

    /// A cover the provider couldn't keep out of the stream is reported as OFF.
    func testFailedCoverIsReportedOff() throws {
        let rig = makeRig()
        let privacy = FakePrivacy()
        privacy.fails = true
        rig.host.privacy = privacy
        live(rig)
        rig.client.send(Channel.privacyScreen(.frosted))
        waitUntil(3, "asked") { privacy.modes == [.frosted] }
        rig.client.send(Channel.ping(id: 5))
        waitUntil(3, "pong") { rig.clientRec.pongs.contains { $0.id == 5 } }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(status(rig)?.privacyScreen ?? .off, .off)
        rig.client.end()
    }

    /// Never in a terminal-only or paused session.
    func testTerminalOnlyAndPausedSessionsAreNotCovered() throws {
        let rig = makeRig()
        let privacy = FakePrivacy()
        rig.host.privacy = privacy
        rig.client.options.terminalOnly = true
        live(rig)
        XCTAssertEqual(features(rig)?.privacyScreen, false)
        rig.client.send(Channel.privacyScreen(.opaque))
        rig.client.send(Channel.ping(id: 8))
        waitUntil(3, "pong") { rig.clientRec.pongs.contains { $0.id == 8 } }
        XCTAssertEqual(privacy.modes, [])
        rig.client.end()

        let rig2 = makeRig()
        let privacy2 = FakePrivacy()
        rig2.host.privacy = privacy2
        live(rig2)
        rig2.host.paused = true
        rig2.client.send(Channel.privacyScreen(.opaque))
        rig2.client.send(Channel.ping(id: 9))
        waitUntil(3, "pong") { rig2.clientRec.pongs.contains { $0.id == 9 } }
        XCTAssertEqual(privacy2.modes, [])
        rig2.client.end()
    }
}
