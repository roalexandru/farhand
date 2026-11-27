import CoreGraphics
import FarhandCore
import XCTest
@testable import FarhandClient

final class TrackpadTests: XCTestCase {
    func make(_ mode: TrackpadInterpreter.Mode = .trackpad) -> TrackpadInterpreter {
        var t = TrackpadInterpreter()
        t.mode = mode
        t.viewport.viewSize = CGSize(width: 390, height: 844)
        t.viewport.remoteSize = CGSize(width: 1920, height: 1080)
        t.viewport.viewScale = 3
        return t
    }

    func buttons(_ a: [PointerAction]) -> [String] {
        a.compactMap {
            if case let .button(b, down, _, n) = $0 { return "\(b == .left ? "L" : "R")\(down ? "↓" : "↑")\(n)" }
            return nil
        }
    }

    func testTapClicksAtCursor() {
        var t = make()
        t.setCursor(CGPoint(x: 0.3, y: 0.4))
        _ = t.touches([CGPoint(x: 100, y: 100)], time: 0)
        let a = t.end(time: 0.1)
        XCTAssertEqual(buttons(a), ["L↓1", "L↑1"])
        if case let .button(_, _, at, _) = a[0] { XCTAssertEqual(at, CGPoint(x: 0.3, y: 0.4)) }
    }

    func testDoubleTapSendsClickCountTwo() {
        var t = make()
        _ = t.touches([CGPoint(x: 100, y: 100)], time: 0)
        _ = t.end(time: 0.08)
        _ = t.touches([CGPoint(x: 102, y: 101)], time: 0.2)
        XCTAssertEqual(buttons(t.end(time: 0.28)), ["L↓2", "L↑2"])
    }

    func testOneFingerMovesRelatively() {
        var t = make()
        t.setCursor(CGPoint(x: 0.5, y: 0.5))
        _ = t.touches([CGPoint(x: 100, y: 100)], time: 0)
        var moves: [CGPoint] = []
        for i in 1...10 {
            for a in t.touches([CGPoint(x: 100 + CGFloat(i) * 5, y: 100)], time: Double(i) / 60) {
                if case .move(let p) = a { moves.append(p) }
            }
        }
        XCTAssertFalse(moves.isEmpty)
        XCTAssertGreaterThan(moves.last!.x, 0.5)
        XCTAssertEqual(moves.last!.y, 0.5, accuracy: 1e-6)
        XCTAssertTrue(buttons(t.end(time: 0.5)).isEmpty, "a move is not a click")
    }

    func testTwoFingerTapRightClicks() {
        var t = make()
        _ = t.touches([CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 100)], time: 0)
        XCTAssertEqual(buttons(t.end(time: 0.12)), ["R↓1", "R↑1"])
    }

    func testTwoFingerScrollIsNatural() {
        var t = make()
        _ = t.touches([CGPoint(x: 100, y: 300), CGPoint(x: 160, y: 300)], time: 0)
        var all: [PointerAction] = []
        for i in 1...10 {
            let y = 300 - CGFloat(i) * 8 // fingers move up
            all += t.touches([CGPoint(x: 100, y: y), CGPoint(x: 160, y: y)], time: Double(i) / 60)
        }
        all += t.end(time: 0.2)
        var phases: [FHScrollPhase] = []
        var totalDY: CGFloat = 0
        for a in all { if case let .scroll(_, dy, p) = a { phases.append(p); totalDY += dy } }
        XCTAssertEqual(phases.first, .began)
        XCTAssertEqual(phases.last, .ended)
        XCTAssertGreaterThan(totalDY, 0, "finger up scrolls content down (+dy)")
    }

    func testScrollMomentumDecays() {
        var t = make()
        _ = t.touches([CGPoint(x: 100, y: 600), CGPoint(x: 160, y: 600)], time: 0)
        for i in 1...10 {
            let y = 600 - CGFloat(i) * 30
            _ = t.touches([CGPoint(x: 100, y: y), CGPoint(x: 160, y: y)], time: Double(i) / 60)
        }
        _ = t.end(time: 10.0 / 60 + 0.01)
        XCTAssertTrue(t.isAnimating)
        var steps = 0
        var time = 10.0 / 60 + 0.01
        while t.isAnimating && steps < 1000 {
            time += 1.0 / 60
            let a = t.tick(time: time)
            if case let .scroll(_, _, p)? = a.first { XCTAssertEqual(p, .momentum) }
            steps += 1
        }
        XCTAssertGreaterThan(steps, 5)
        XCTAssertLessThan(steps, 1000, "momentum stops")
    }

    func testPinchZoomsAroundCursor() {
        var t = make()
        t.setCursor(CGPoint(x: 0.25, y: 0.5))
        let anchorBefore = t.viewport.viewPoint(fromRemote: t.cursor)
        _ = t.touches([CGPoint(x: 150, y: 400), CGPoint(x: 250, y: 400)], time: 0)
        var changed = false
        for i in 1...10 {
            let d = 50 + CGFloat(i) * 10
            for a in t.touches([CGPoint(x: 200 - d, y: 400), CGPoint(x: 200 + d, y: 400)], time: Double(i) / 60) where a == .viewportChanged { changed = true }
        }
        _ = t.end(time: 0.3)
        XCTAssertTrue(changed)
        XCTAssertGreaterThan(t.viewport.zoom, 1.5)
        // The point under the cursor stays put (no pan during a pure pinch, modulo clamping at edges).
        let anchorAfter = t.viewport.remotePoint(fromView: anchorBefore)
        XCTAssertEqual(anchorAfter.x, 0.25, accuracy: 0.05)
    }

    /// The bug: zoomed in, pinching closed from a wide spread with one finger moving
    /// more than the other moved the centroid past the scroll threshold before the
    /// spread changed 12%, so zoom-out became a scroll. Both modes.
    func testWidePinchCloseZoomsOutNotScrolls() {
        for mode in [TrackpadInterpreter.Mode.trackpad, .touch] {
            var t = make(mode)
            t.viewport.zoom(by: 3, anchor: CGPoint(x: 200, y: 400))
            let before = t.viewport.zoom
            var a = t.touches([CGPoint(x: 50, y: 400), CGPoint(x: 350, y: 400)], time: 0)
            for i in 1...20 {
                // Left finger nearly still, right finger sweeps in: centroid moves with it.
                a += t.touches([CGPoint(x: 50 + CGFloat(i), y: 400), CGPoint(x: 350 - CGFloat(i) * 8, y: 400 - CGFloat(i))], time: Double(i) / 60)
            }
            a += t.end(time: 0.5)
            XCTAssertFalse(a.contains { if case .scroll = $0 { true } else { false } }, "\(mode) scrolled")
            XCTAssertLessThan(t.viewport.zoom, before * 0.7, "\(mode) didn't zoom out")
        }
    }

    /// Two fingers moving together with a little drift in spacing is still a scroll.
    func testParallelDragWithDriftStillScrolls() {
        var t = make()
        var a = t.touches([CGPoint(x: 150, y: 400), CGPoint(x: 250, y: 400)], time: 0)
        for i in 1...10 {
            a += t.touches([CGPoint(x: 150, y: 400 - CGFloat(i) * 6), CGPoint(x: 250 + CGFloat(i) * 0.4, y: 400 - CGFloat(i) * 6)], time: Double(i) / 60)
        }
        a += t.end(time: 0.3)
        XCTAssertTrue(a.contains { if case .scroll(_, _, .changed) = $0 { true } else { false } })
        XCTAssertEqual(t.viewport.zoom, 1, accuracy: 0.001)
    }

    func testDoubleTapHoldDrags() {
        var t = make()
        _ = t.touches([CGPoint(x: 100, y: 100)], time: 0)
        _ = t.end(time: 0.08)
        var a = t.touches([CGPoint(x: 100, y: 100)], time: 0.2)
        for i in 1...10 { a += t.touches([CGPoint(x: 100 + CGFloat(i) * 6, y: 100)], time: 0.2 + Double(i) / 60) }
        a += t.end(time: 0.6)
        XCTAssertEqual(buttons(a), ["L↓1", "L↑1"])
        // Moves happen between down and up.
        let downIdx = a.firstIndex { if case .button(_, true, _, _) = $0 { true } else { false } }!
        XCTAssertTrue(a[downIdx...].contains { if case .move = $0 { true } else { false } })
    }

    func testTouchModeTapJumpsAndClicks() {
        var t = make(.touch)
        let target = CGPoint(x: 195, y: 422) // view center => remote center
        let begin = t.touches([target], time: 0)
        XCTAssertEqual(begin, [.move(CGPoint(x: 0.5, y: 0.5))])
        XCTAssertEqual(buttons(t.end(time: 0.1)), ["L↓1", "L↑1"])
    }

    func testTouchModeLongPressRightClicks() {
        var t = make(.touch)
        _ = t.touches([CGPoint(x: 195, y: 422)], time: 0)
        XCTAssertTrue(t.tick(time: 0.3).isEmpty)
        XCTAssertEqual(buttons(t.tick(time: 0.6)), ["R↓1", "R↑1"])
        XCTAssertTrue(buttons(t.end(time: 0.8)).isEmpty, "no extra click on release")
    }

    func testTouchModeDrag() {
        var t = make(.touch)
        var a = t.touches([CGPoint(x: 195, y: 422)], time: 0)
        for i in 1...5 { a += t.touches([CGPoint(x: 195 + CGFloat(i) * 10, y: 422)], time: Double(i) / 60) }
        a += t.end(time: 0.3)
        XCTAssertEqual(buttons(a), ["L↓1", "L↑1"])
    }
}
