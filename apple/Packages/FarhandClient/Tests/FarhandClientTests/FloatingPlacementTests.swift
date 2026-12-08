import CoreGraphics
@testable import FarhandClient
import XCTest

/// The movable session bar: it stays whole on screen and lands where it was let go.
final class FloatingPlacementTests: XCTestCase {
    let phone = CGSize(width: 390, height: 800)
    let bar = CGSize(width: 330, height: 48)
    let dot = CGSize(width: 48, height: 48)
    let m = FloatingPlacement.margin

    func testStandardIsBottomCentre() {
        let c = FloatingPlacement.standard.center(in: phone, item: bar)
        XCTAssertEqual(c.x, 195)
        XCTAssertEqual(c.y, 800 - 24 - m)
    }

    func testReleaseWhereLetGo() {
        let p = FloatingPlacement.released(at: CGPoint(x: 100, y: 300), container: phone, item: dot)
        let c = p.center(in: phone, item: dot)
        XCTAssertEqual(c.x, 100, accuracy: 0.01)
        XCTAssertEqual(c.y, 300, accuracy: 0.01)
    }

    func testNeverLeavesTheScreen() {
        let p = FloatingPlacement.released(at: CGPoint(x: -500, y: 5000), container: phone, item: dot)
        let c = p.center(in: phone, item: dot)
        XCTAssertEqual(c.x, 24 + m)
        XCTAssertEqual(c.y, 800 - 24 - m)
        let dragged = FloatingPlacement.clamp(CGPoint(x: 9999, y: -9999), container: phone, item: bar)
        XCTAssertEqual(dragged.x, 390 - 165 - m)
        XCTAssertEqual(dragged.y, 24 + m)
    }

    func testSnapsToCentreLineAndBottom() {
        let p = FloatingPlacement.released(at: CGPoint(x: 195 + 20, y: 800 - 24 - m - 20), container: phone, item: dot)
        XCTAssertEqual(p, .standard)
        let off = FloatingPlacement.released(at: CGPoint(x: 195 + 40, y: 400), container: phone, item: dot)
        XCTAssertNotEqual(off.x, 0.5)
    }

    /// Collapsed in a corner, then expanded: the wider bar slides in to stay whole.
    func testGrowingBarStaysWhole() {
        let corner = FloatingPlacement.released(at: CGPoint(x: 400, y: 0), container: phone, item: dot)
        XCTAssertEqual(corner.x, 1)
        let c = corner.center(in: phone, item: bar)
        XCTAssertEqual(c.x + bar.width / 2, 390 - m)
        XCTAssertEqual(c.y - bar.height / 2, m)
    }

    /// Rotation and the keyboard change the room; the same place maps into it.
    func testKeepsItsPlaceAcrossRotationAndKeyboard() {
        let p = FloatingPlacement(x: 0, y: 0.5)
        for room in [CGSize(width: 800, height: 390), CGSize(width: 390, height: 420)] {
            let c = p.center(in: room, item: dot)
            XCTAssertEqual(c.x, 24 + m)
            XCTAssertEqual(c.y, room.height / 2, accuracy: 0.01)
        }
    }

    func testTooSmallRoomCentres() {
        let c = FloatingPlacement(x: 1, y: 1).center(in: CGSize(width: 200, height: 40), item: bar)
        XCTAssertEqual(c, CGPoint(x: 100, y: 20))
        XCTAssertEqual(FloatingPlacement.released(at: .zero, container: CGSize(width: 200, height: 40), item: bar).x, 0.5)
    }

    func testStoredRoundTripAndBadValues() {
        let p = FloatingPlacement(x: 0.25, y: 0.75)
        XCTAssertEqual(FloatingPlacement(stored: p.stored), p)
        XCTAssertEqual(FloatingPlacement(stored: ""), .standard)
        XCTAssertEqual(FloatingPlacement(stored: "nan,inf"), FloatingPlacement(x: 0.5, y: 1))
        XCTAssertEqual(FloatingPlacement(stored: "-3,7"), FloatingPlacement(x: 0, y: 1))
    }

    /// Collapsing keeps the chevron where it was tapped (it jumped ~200 pt before).
    func testCollapseKeepsTheTrailingEdge() {
        let p = FloatingPlacement.at(CGPoint(x: 212, y: 300), container: phone, item: bar)
        let before = p.center(in: phone, item: bar)
        let collapsed = p.keepingTrailingEdge(container: phone, from: bar, to: dot)
        let after = collapsed.center(in: phone, item: dot)
        XCTAssertEqual(after.x + dot.width / 2, before.x + bar.width / 2, accuracy: 0.01)
        XCTAssertEqual(after.y, before.y, accuracy: 0.01)
        // And back: the expanded bar returns to where it was.
        let expanded = collapsed.keepingTrailingEdge(container: phone, from: dot, to: bar)
        XCTAssertEqual(expanded.center(in: phone, item: bar).x, before.x, accuracy: 0.01)
    }

    func testCentredStaysCentred() {
        XCTAssertEqual(FloatingPlacement.standard.keepingTrailingEdge(container: phone, from: bar, to: dot), .standard)
    }
}
