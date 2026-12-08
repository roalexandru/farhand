import Foundation
import XCTest
@testable import FarhandCore

/// Security review F-05 / F-28 / F-15: every stop path works while a session is
/// still connecting, setup re-checks trust and pause at each step, a session
/// that never goes live is torn down, and capture never outlives its session.
extension LoopbackTests {
    /// /ice that takes `seconds` (a slow or stalling Worker).
    func slowIce(_ seconds: Double) -> () async throws -> IceConfig {
        { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return IceConfig(servers: [], forceRelay: false) }
    }

    func isConnecting(_ host: HostService) -> Bool {
        if case .connecting = host.sessionPhase { return true }
        return false
    }

    func testHotkeyDuringConnectingStopsSession() throws {
        let rig = makeRig(ice: slowIce(1))
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "host connecting") { isConnecting(rig.host) }
        rig.host.endSessionNow(reason: .hotkey)
        XCTAssertEqual(rig.host.sessionPhase, .idle, "synchronous stop also covers the connecting phase")
        waitUntil(2, "client told") { rig.clientRec.phase == .ended(.hotkey) }
        Thread.sleep(forTimeInterval: 1.5) // the stalled /ice call returns
        XCTAssertEqual(rig.host.sessionPhase, .idle)
        XCTAssertFalse(rig.media.capturing, "capture must not start for a session that was ended")
        XCTAssertEqual(rig.clientRec.counter.frames, 0)
        XCTAssertFalse(rig.clientRec.phases.contains(.live))
    }

    func testPauseDuringConnectingRefusesAnswer() throws {
        let rig = makeRig(ice: slowIce(0.8))
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "host connecting") { isConnecting(rig.host) }
        rig.host.paused = true // flag only; setup must notice it on its own
        waitUntil(3, "paused reject") {
            if case .failed(let m)? = rig.clientRec.phase { return m.contains("paused") }
            return false
        }
        waitUntil(1, "host idle") { rig.host.sessionPhase == .idle }
        XCTAssertFalse(rig.media.capturing)
        XCTAssertEqual(rig.clientRec.counter.frames, 0)
    }

    func testRevokeDuringConnectingEndsSession() throws {
        let rig = makeRig(ice: slowIce(0.8))
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "host connecting") { isConnecting(rig.host) }
        let clientID = try XCTUnwrap(rig.hostTrust.all.first?.deviceID)
        rig.hostTrust.remove(clientID) // e.g. Remove in the menu while the offer is in flight
        waitUntil(1, "host idle") { rig.host.sessionPhase == .idle }
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertFalse(rig.clientRec.phases.contains(.live), "an untrusted device never goes live")
        XCTAssertFalse(rig.media.capturing)
        XCTAssertEqual(rig.clientRec.counter.frames, 0)
    }

    /// A setup that stalls (here: /ice never answers in time) is torn down by the setup deadline.
    func testConnectDeadlineTearsDownStalledSession() throws {
        let saved = HostService.setupTimeout
        HostService.setupTimeout = 1
        defer { HostService.setupTimeout = saved }
        let rig = makeRig(ice: slowIce(5))
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "host connecting") { isConnecting(rig.host) }
        let t0 = Date()
        waitUntil(3, "deadline") { rig.host.sessionPhase == .idle }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 2.5)
        waitUntil(2, "client told") { rig.clientRec.phase == .ended(.error) }
        XCTAssertEqual(rig.client.endMessage, EndMessage.setupTimeout, "and why")
        XCTAssertFalse(rig.media.capturing)
    }

    /// The connect deadline counts from the answer, not from the offer: a slow /ice call
    /// (up to its own timeout) must not use up the time ICE needs.
    func testSlowSetupStillGetsFullConnectDeadline() throws {
        let saved = HostService.connectTimeout
        HostService.connectTimeout = 1
        defer { HostService.connectTimeout = saved }
        let rig = makeRig(ice: slowIce(1.5))
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(6, "live despite slow setup") { rig.clientRec.phase == .live }
        if case .live = rig.host.sessionPhase {} else { XCTFail("host should be live") }
        rig.client.end()
    }

    /// A capture start still in flight when the session ends is stopped once it finishes.
    func testCaptureStartFinishingAfterEndIsStopped() throws {
        let rig = makeRig()
        rig.media.startDelay = 0.8
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "host connecting") { isConnecting(rig.host) }
        Thread.sleep(forTimeInterval: 0.2) // startVideo is now in flight
        rig.host.endSessionNow(reason: .user)
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertFalse(rig.media.capturing, "capture must never run without a session")
        XCTAssertEqual(rig.host.sessionPhase, .idle)
    }

    /// Malformed input from a paired client is dropped at the HostService boundary;
    /// the session survives and later valid input still arrives.
    func testMalformedInputIsDropped() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live }
        var badButton = Channel.button(.left, down: true, x: 0.5, y: 0.5)
        badButton.pointerButton.button = .UNRECOGNIZED(-1)
        rig.client.send(badButton)
        rig.client.send(Channel.scroll(dx: .nan, dy: .infinity, phase: .changed))
        rig.client.send(Channel.scroll(dx: 0, dy: 1e20, phase: .changed))
        rig.client.send(Channel.key(usage: 0x04, down: true, modifiers: 0))
        waitUntil(3, "valid inputs") { rig.media.inputCount >= 2 }
        Thread.sleep(forTimeInterval: 0.2)
        let inputs = rig.media.lock.withLock { rig.media.inputs }
        XCTAssertEqual(inputs.count, 2, "the bad button and the NaN scroll never reach the media provider")
        XCTAssertEqual(inputs.first?.scroll.dy, ChannelLimits.maxScrollDelta, "huge delta clamped")
        if case .live = rig.host.sessionPhase {} else { XCTFail("session should survive bad input") }
        rig.client.end()
    }

    /// While paused, a live session's input is ignored even before teardown lands.
    func testPausedHostIgnoresInput() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live }
        rig.host.paused = true
        rig.client.send(Channel.key(usage: 0x04, down: true, modifiers: 0))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(rig.media.inputCount, 0)
        rig.client.end()
    }
}
