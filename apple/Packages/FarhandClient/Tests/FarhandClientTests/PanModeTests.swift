import CoreGraphics
import FarhandCore
import XCTest
@testable import FarhandClient

/// Pan mode (hand tool): look around without touching the Mac.
final class PanModeTests: XCTestCase {
    func make() -> TrackpadInterpreter {
        var t = TrackpadInterpreter()
        t.mode = .pan
        t.viewport.viewSize = CGSize(width: 390, height: 844)
        t.viewport.remoteSize = CGSize(width: 1920, height: 1080)
        t.viewport.viewScale = 3
        return t
    }

    /// Nothing but viewport changes may come out of pan mode.
    func assertViewportOnly(_ a: [PointerAction], file: StaticString = #filePath, line: UInt = #line) {
        for x in a where x != .viewportChanged { XCTFail("pan mode emitted \(x)", file: file, line: line) }
    }

    func testModeCycle() {
        XCTAssertEqual(TrackpadInterpreter.Mode.trackpad.next, .touch)
        XCTAssertEqual(TrackpadInterpreter.Mode.touch.next, .pan)
        XCTAssertEqual(TrackpadInterpreter.Mode.pan.next, .trackpad)
        XCTAssertEqual(TrackpadInterpreter.Mode(rawValue: "pan"), .pan)
    }

    func testTapAndDragSendNothingToHost() {
        var t = make()
        let cursor = t.cursor
        assertViewportOnly(t.touches([CGPoint(x: 100, y: 400)], time: 0))
        assertViewportOnly(t.end(time: 0.1))                       // tap: no click
        assertViewportOnly(t.touches([CGPoint(x: 100, y: 400)], time: 1))
        for i in 1...10 { assertViewportOnly(t.touches([CGPoint(x: 100 + CGFloat(i) * 15, y: 400)], time: 1 + Double(i) / 60)) }
        assertViewportOnly(t.end(time: 1.3))                       // drag: no button, no move
        // Two-finger drag would scroll in other modes; here it's a pan.
        assertViewportOnly(t.touches([CGPoint(x: 100, y: 400), CGPoint(x: 200, y: 400)], time: 2))
        for i in 1...10 { assertViewportOnly(t.touches([CGPoint(x: 100, y: 400 + CGFloat(i) * 10), CGPoint(x: 200, y: 400 + CGFloat(i) * 10)], time: 2 + Double(i) / 60)) }
        assertViewportOnly(t.end(time: 2.3))
        XCTAssertEqual(t.cursor, cursor, "remote cursor untouched")
        XCTAssertTrue(t.tick(time: 5).isEmpty, "no long-press right-click, no momentum")
    }

    func testDragPansWhenZoomed() {
        var t = make()
        t.viewport.zoom(by: 3, anchor: CGPoint(x: 195, y: 422))
        let before = t.viewport.center
        _ = t.touches([CGPoint(x: 200, y: 400)], time: 0)
        var changed = false
        for i in 1...10 where t.touches([CGPoint(x: 200 + CGFloat(i) * 10, y: 400)], time: Double(i) / 60).contains(.viewportChanged) { changed = true }
        _ = t.end(time: 0.3)
        XCTAssertTrue(changed)
        XCTAssertLessThan(t.viewport.center.x, before.x, "content follows the finger: dragging right reveals what's to the left")
    }

    func testPinchZoomsAroundFingers() {
        var t = make()
        let anchor = CGPoint(x: 120, y: 420)
        let remoteUnder = t.viewport.remotePoint(fromView: anchor)
        _ = t.touches([CGPoint(x: anchor.x - 40, y: anchor.y), CGPoint(x: anchor.x + 40, y: anchor.y)], time: 0)
        for i in 1...10 {
            let d = 40 + CGFloat(i) * 8
            assertViewportOnly(t.touches([CGPoint(x: anchor.x - d, y: anchor.y), CGPoint(x: anchor.x + d, y: anchor.y)], time: Double(i) / 60))
        }
        _ = t.end(time: 0.3)
        XCTAssertGreaterThan(t.viewport.zoom, 1.5)
        let after = t.viewport.remotePoint(fromView: anchor)
        XCTAssertEqual(after.x, remoteUnder.x, accuracy: 0.05, "the point between the fingers stays put")
    }

    func testDoubleTapZoomsInThenBackToFit() {
        var t = make()
        _ = t.touches([CGPoint(x: 100, y: 400)], time: 0); _ = t.end(time: 0.05)
        _ = t.touches([CGPoint(x: 102, y: 401)], time: 0.2)
        XCTAssertEqual(t.end(time: 0.25), [.viewportChanged])
        XCTAssertEqual(t.viewport.zoom, 2.5, accuracy: 0.01)
        _ = t.touches([CGPoint(x: 100, y: 400)], time: 1); _ = t.end(time: 1.05)
        _ = t.touches([CGPoint(x: 100, y: 400)], time: 1.2)
        XCTAssertEqual(t.end(time: 1.25), [.viewportChanged])
        XCTAssertEqual(t.viewport.zoom, 1)
    }
}
