import CoreGraphics
import FarhandCore
import ScreenCaptureKit
import XCTest
@testable import FarhandHost

/// A session must survive the display sleeping, the screen locking or the display
/// changing (2026-11-28: a phone session ended "by an error" 11 s after the host's
/// display woke, when the lock screen turned it off again).
final class CaptureRestartTests: XCTestCase {
    func testBudgetAllowsAFewRestartsThenGivesUp() {
        var b = CaptureRestartBudget(limit: 3, window: 60)
        XCTAssertTrue(b.allow(now: 0))
        XCTAssertTrue(b.allow(now: 10))
        XCTAssertTrue(b.allow(now: 20))
        XCTAssertFalse(b.allow(now: 30), "a display that keeps dropping out ends the session")
    }

    func testBudgetRecoversAfterTheWindow() {
        var b = CaptureRestartBudget(limit: 3, window: 60)
        for t in [0.0, 1, 2] { XCTAssertTrue(b.allow(now: t)) }
        XCTAssertFalse(b.allow(now: 59))
        XCTAssertTrue(b.allow(now: 61), "old restarts age out")
    }

    func testDisplayGeometryChange() {
        let a = DisplayGeometry(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), pixelWidth: 2880)
        XCTAssertFalse(a.differs(from: a))
        var resized = a; resized.bounds.size = CGSize(width: 1728, height: 1117)
        XCTAssertTrue(resized.differs(from: a), "resolution change")
        var scaled = a; scaled.pixelWidth = 3456
        XCTAssertTrue(scaled.differs(from: a), "pixel density change")
        var other = a; other.id = 2
        XCTAssertTrue(other.differs(from: a), "new main display")
    }

    func testDeclareActivityReusesItsAssertion() {
        var id = IOPMAssertionID(0)
        XCTAssertTrue(DisplayPower.declareActivity(&id))
        let first = id
        XCTAssertNotEqual(first, 0)
        XCTAssertTrue(DisplayPower.declareActivity(&id))
        XCTAssertEqual(id, first, "re-declaring updates the same assertion instead of piling up new ones")
        XCTAssertEqual(IOPMAssertionRelease(id), kIOReturnSuccess)
    }

    private func makeMedia() -> ScreenCaptureMedia {
        ScreenCaptureMedia(injector: InputInjector(sink: RecordingSink())) {
            PermissionsSnapshot(screenRecording: true, accessibility: true, launchAtLogin: false)
        }
    }

    private func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// A stream that stops mid-session is replaced; the session carries on, frames keep
    /// coming, and the client is told the (possibly new) display.
    func testStoppedStreamIsRestartedNotEnded() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Screen Recording not granted to the test runner")
        let media = makeMedia()
        let errors = Locked<[String]>([])
        let displays = Locked<Int>(0)
        media.onError = { msg in errors.mutate { $0.append(msg) } }
        media.sendToClient = { m in if case .display? = m.kind { displays.mutate { $0 += 1 } } }
        _ = try await media.startVideo(quality: FHVideoQuality(), clientIsPhone: true)
        defer { media.stopVideo() }
        XCTAssertTrue(media.isKeepingDisplayOn, "a live session keeps declaring user activity")
        let first = try XCTUnwrap(media.currentStream)

        try? await first.stopCapture()
        media.stream(first, didStopWithError: NSError(domain: SCStreamErrorDomain, code: -3821))
        await waitUntil(10) { media.currentStream !== first && !media.isRestarting }

        XCTAssertNotIdentical(media.currentStream, first)
        XCTAssertFalse(media.isRestarting)
        XCTAssertEqual(errors.value, [], "the session must not end")
        XCTAssertEqual(displays.value, 1, "client gets the display info again")
        let before = media.framesCaptured
        await waitUntil(3) { media.framesCaptured > before }
        XCTAssertGreaterThan(media.framesCaptured, before, "frames flow from the new stream")
    }

    /// An error from a stream that was already replaced is ignored.
    func testStaleStreamErrorIsIgnored() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Screen Recording not granted to the test runner")
        let media = makeMedia()
        let errors = Locked<[String]>([])
        media.onError = { msg in errors.mutate { $0.append(msg) } }
        _ = try await media.startVideo(quality: FHVideoQuality(), clientIsPhone: true)
        defer { media.stopVideo() }
        let first = try XCTUnwrap(media.currentStream)
        try? await first.stopCapture()
        media.stream(first, didStopWithError: NSError(domain: SCStreamErrorDomain, code: -3821))
        await waitUntil(10) { media.currentStream !== first && !media.isRestarting }
        let second = media.currentStream
        media.stream(first, didStopWithError: NSError(domain: SCStreamErrorDomain, code: -3821))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertIdentical(media.currentStream, second)
        XCTAssertFalse(media.isRestarting)
        XCTAssertEqual(errors.value, [])
    }

    /// A stream that keeps failing ends the session with a readable message.
    func testRepeatedStopsEndTheSession() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Screen Recording not granted to the test runner")
        let media = makeMedia()
        let errors = Locked<[String]>([])
        media.onError = { msg in errors.mutate { $0.append(msg) } }
        _ = try await media.startVideo(quality: FHVideoQuality(), clientIsPhone: true)
        defer { media.stopVideo() }
        for _ in 0..<4 {
            let s = try XCTUnwrap(media.currentStream)
            try? await s.stopCapture()
            media.stream(s, didStopWithError: NSError(domain: SCStreamErrorDomain, code: -3821))
            await waitUntil(10) { (media.currentStream !== s && !media.isRestarting) || !errors.value.isEmpty }
        }
        XCTAssertEqual(errors.value, [CaptureError.stopped.description])
    }

    /// Ending the session stops the keep-display-on declarations.
    func testStopReleasesDisplayActivity() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Screen Recording not granted to the test runner")
        let media = makeMedia()
        _ = try await media.startVideo(quality: FHVideoQuality(), clientIsPhone: true)
        XCTAssertTrue(media.isKeepingDisplayOn)
        media.stopVideo()
        XCTAssertFalse(media.isKeepingDisplayOn)
        XCTAssertFalse(media.isCapturing)
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.withLock { v } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}
