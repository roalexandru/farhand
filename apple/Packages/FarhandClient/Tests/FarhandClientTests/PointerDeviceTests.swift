import CoreGraphics
import FarhandCore
import XCTest
@testable import FarhandClient

/// iPad trackpad / mouse input: absolute pointer, buttons at the cursor, scroll + momentum.
final class PointerDeviceTests: XCTestCase {
    func make(_ mode: TrackpadInterpreter.Mode = .trackpad) -> TrackpadInterpreter {
        var t = TrackpadInterpreter()
        t.mode = mode
        t.viewport.viewSize = CGSize(width: 390, height: 844)
        t.viewport.remoteSize = CGSize(width: 1920, height: 1080)
        t.viewport.viewScale = 3
        return t
    }

    func testPointerIsAbsolute() {
        var t = make()
        XCTAssertEqual(t.pointer(at: CGPoint(x: 0, y: 422)), [.move(CGPoint(x: 0, y: 0.5))])
        XCTAssertEqual(t.cursor, CGPoint(x: 0, y: 0.5))
        // Letterbox above the image clamps to the top edge.
        _ = t.pointer(at: CGPoint(x: 195, y: 10))
        XCTAssertEqual(t.cursor, CGPoint(x: 0.5, y: 0))
    }

    func testPointerAtSameSpotSendsNothing() {
        var t = make()
        _ = t.pointer(at: CGPoint(x: 195, y: 422))
        XCTAssertTrue(t.pointer(at: CGPoint(x: 195, y: 422)).isEmpty)
    }

    func testPointerFollowsViewportAfterResize() {
        var t = make()
        t.viewport.viewSize = CGSize(width: 844, height: 390) // rotated / unfolded
        _ = t.pointer(at: CGPoint(x: 422, y: 195))
        XCTAssertEqual(t.cursor.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(t.cursor.y, 0.5, accuracy: 1e-9)
    }

    func testButtonsGoToCursor() {
        var t = make()
        t.setCursor(CGPoint(x: 0.25, y: 0.75))
        XCTAssertEqual(t.pointerButton(.right, down: true, clickCount: 1),
                       [.button(.right, down: true, at: CGPoint(x: 0.25, y: 0.75), clickCount: 1)])
        XCTAssertEqual(t.pointerButton(.left, down: false, clickCount: 0),
                       [.button(.left, down: false, at: CGPoint(x: 0.25, y: 0.75), clickCount: 1)], "click count is at least 1")
    }

    func testPanModeSendsNoPointerInput() {
        var t = make(.pan)
        XCTAssertTrue(t.pointer(at: CGPoint(x: 10, y: 400)).isEmpty)
        XCTAssertTrue(t.pointerButton(.left, down: true, clickCount: 1).isEmpty)
        XCTAssertTrue(t.pointerScroll(CGVector(dx: 0, dy: 10), phase: .began, time: 0).isEmpty)
    }

    func testPanModeScrollPansWhenZoomed() {
        var t = make(.pan)
        t.viewport.zoom = 4
        XCTAssertEqual(t.pointerScroll(CGVector(dx: 30, dy: 0), phase: .changed, time: 0), [.viewportChanged])
        XCTAssertLessThan(t.viewport.center.x, 0.5)
    }

    func testScrollUsesNaturalDirection() {
        var t = make()
        XCTAssertEqual(t.pointerScroll(.zero, phase: .began, time: 0), [.scroll(dx: 0, dy: 0, phase: .began)])
        // Fingers move up on the trackpad (content follows) => see lower content => +dy.
        XCTAssertEqual(t.pointerScroll(CGVector(dx: 0, dy: -20), phase: .changed, time: 0.016),
                       [.scroll(dx: 0, dy: 20, phase: .changed)])
        XCTAssertTrue(t.pointerScroll(.zero, phase: .changed, time: 0.03).isEmpty, "no empty deltas")
    }

    func testFastScrollEndStartsMomentum() {
        var t = make()
        _ = t.pointerScroll(.zero, phase: .began, time: 0)
        XCTAssertEqual(t.pointerScroll(.zero, phase: .ended, velocity: CGVector(dx: 0, dy: -900), time: 0.1),
                       [.scroll(dx: 0, dy: 0, phase: .ended)])
        XCTAssertTrue(t.isAnimating)
        let m = t.tick(time: 0.116)
        guard case let .scroll(_, dy, phase)? = m.first else { return XCTFail("expected momentum") }
        XCTAssertEqual(phase, .momentum)
        XCTAssertGreaterThan(dy, 0)
        // Decays to a stop.
        var time = 0.116
        while t.isAnimating, time < 5 { time += 1.0 / 60; _ = t.tick(time: time) }
        XCTAssertFalse(t.isAnimating)
    }

    func testSlowScrollEndHasNoMomentum() {
        var t = make()
        _ = t.pointerScroll(.zero, phase: .began, time: 0)
        _ = t.pointerScroll(.zero, phase: .ended, velocity: CGVector(dx: 0, dy: -50), time: 0.1)
        XCTAssertFalse(t.isAnimating)
    }

    func testNewScrollStopsMomentum() {
        var t = make()
        _ = t.pointerScroll(.zero, phase: .ended, velocity: CGVector(dx: 0, dy: -900), time: 0)
        XCTAssertTrue(t.isAnimating)
        _ = t.pointerScroll(.zero, phase: .began, time: 0.05)
        XCTAssertFalse(t.isAnimating)
    }
}
