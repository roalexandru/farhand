import CoreGraphics
import XCTest
@testable import FarhandClient

final class ViewportTests: XCTestCase {
    func vp(view: CGSize = CGSize(width: 400, height: 800), remote: CGSize = CGSize(width: 1920, height: 1080)) -> Viewport {
        var v = Viewport()
        v.viewSize = view
        v.remoteSize = remote
        v.viewScale = 2
        return v
    }

    func testFitLetterboxes() {
        let v = vp()
        XCTAssertEqual(v.contentRect.width, 400, accuracy: 0.001)
        XCTAssertEqual(v.contentRect.height, 225, accuracy: 0.001)
        XCTAssertEqual(v.contentRect.midY, 400, accuracy: 0.001)
        XCTAssertEqual(v.remotePoint(fromView: CGPoint(x: 200, y: 400)), CGPoint(x: 0.5, y: 0.5))
        // Letterbox clamps to the edge.
        XCTAssertEqual(v.remotePoint(fromView: CGPoint(x: 0, y: 0)).y, 0)
        XCTAssertFalse(v.containsView(CGPoint(x: 10, y: 10)))
    }

    func testRoundTrip() {
        var v = vp()
        v.zoom(by: 3, anchor: CGPoint(x: 120, y: 380))
        for p in [CGPoint(x: 0.2, y: 0.3), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.7, y: 0.52)] {
            let back = v.remotePoint(fromView: v.viewPoint(fromRemote: p))
            XCTAssertEqual(back.x, p.x, accuracy: 1e-6)
            XCTAssertEqual(back.y, p.y, accuracy: 1e-6)
        }
    }

    func testZoomKeepsAnchorFixed() {
        var v = vp(view: CGSize(width: 800, height: 450))
        let anchor = CGPoint(x: 300, y: 200)
        let before = v.remotePoint(fromView: anchor)
        v.zoom(by: 2, anchor: anchor)
        let after = v.remotePoint(fromView: anchor)
        XCTAssertEqual(before.x, after.x, accuracy: 1e-6)
        XCTAssertEqual(before.y, after.y, accuracy: 1e-6)
        XCTAssertEqual(v.zoom, 2)
    }

    func testZoomClamps() {
        var v = vp()
        v.zoom(by: 100, anchor: .zero)
        XCTAssertEqual(v.zoom, Viewport.maxZoom)
        v.zoom(by: 0.001, anchor: .zero)
        XCTAssertEqual(v.zoom, 1)
        XCTAssertEqual(v.center, CGPoint(x: 0.5, y: 0.5))
    }

    func testPanStaysInsideContent() {
        var v = vp(view: CGSize(width: 800, height: 450))
        v.zoom(by: 2, anchor: CGPoint(x: 400, y: 225))
        v.pan(by: CGVector(dx: 10_000, dy: 10_000))
        XCTAssertEqual(v.contentRect.minX, 0, accuracy: 0.001)
        XCTAssertEqual(v.contentRect.minY, 0, accuracy: 0.001)
        v.pan(by: CGVector(dx: -10_000, dy: -10_000))
        XCTAssertEqual(v.contentRect.maxX, 800, accuracy: 0.001)
        XCTAssertEqual(v.contentRect.maxY, 450, accuracy: 0.001)
    }

    func testActualSizeIsOnePixelPerPixel() {
        var v = vp(view: CGSize(width: 800, height: 600))
        v.mode = .actual
        XCTAssertEqual(v.contentSize.width, 960, accuracy: 0.001) // 1920 px / 2x backing
        v.center = CGPoint(x: 0, y: 0)
        v.clampCenter()
        XCTAssertEqual(v.contentRect.minX, 0, accuracy: 0.001)
    }

    func testFollowCursorKeepsItVisible() {
        var v = vp(view: CGSize(width: 800, height: 450))
        v.zoom(by: 4, anchor: CGPoint(x: 400, y: 225))
        let cursor = CGPoint(x: 0.95, y: 0.9)
        v.follow(cursor: cursor)
        let p = v.viewPoint(fromRemote: cursor)
        XCTAssertTrue(CGRect(origin: .zero, size: v.viewSize).contains(p), "\(p)")
    }

    func testNDCTransformFullView() {
        let v = vp(view: CGSize(width: 1920, height: 1080))
        let t = v.ndcTransform
        XCTAssertEqual(t.0, 1, accuracy: 1e-5); XCTAssertEqual(t.1, 1, accuracy: 1e-5)
        XCTAssertEqual(t.2, 0, accuracy: 1e-5); XCTAssertEqual(t.3, 0, accuracy: 1e-5)
    }
}
