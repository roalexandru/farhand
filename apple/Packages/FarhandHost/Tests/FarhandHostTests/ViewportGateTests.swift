import CoreGraphics
import FarhandCore
import XCTest
@testable import FarhandHost

final class ViewportGateTests: XCTestCase {
    /// The reported monitor: 5120x1440 pixels, 2560x720 points (HiDPI), streamed at 4096x1152.
    private let displayPt = CGSize(width: 2560, height: 720)
    private let native = PixelSize(width: 5120, height: 1440)
    private let profile = QualityProfile.resolve(FHVideoQuality(), nativeWidth: 5120, nativeHeight: 1440, clientIsPhone: true)
    private let full = PixelSize(width: 4096, height: 1152)

    private func request(_ g: UInt32, _ r: CGRect, _ w: UInt32 = 2560, _ h: UInt32 = 1440) -> FHSetViewport {
        var v = FHSetViewport()
        v.generation = g; v.x = Float(r.minX); v.y = Float(r.minY); v.width = Float(r.width); v.height = Float(r.height)
        v.widthPx = w; v.heightPx = h
        return v
    }

    func testPlanUsesTheDisplaysOwnPixels() throws {
        let c = try XCTUnwrap(ViewportGate.plan(request(3, CGRect(x: 0.25, y: 0, width: 0.5, height: 1)), displayPt: displayPt, nativePx: native, profile: profile))
        XCTAssertEqual(c.generation, 3)
        XCTAssertEqual(c.sourcePt, CGRect(x: 640, y: 0, width: 1280, height: 720))
        XCTAssertEqual(c.content, PixelSize(width: 2560, height: 1440), "half the display at its own pixels: 1.6x the whole stream's detail")
        XCTAssertEqual(c.frame, PixelSize(width: 2560, height: 1456))
        XCTAssertEqual(c.applied.widthPx, 2560)
    }

    func testPlanNeverExceedsNativeOrLimits() throws {
        // The client asks for more than the area has: native pixels it is.
        let c = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 0.25, height: 0.5), 8000, 8000), displayPt: displayPt, nativePx: native, profile: profile))
        XCTAssertEqual(c.content, PixelSize(width: 1280, height: 720))
        // The whole display: the profile's limit (4096 wide).
        let w = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 1, height: 1), 8000, 8000), displayPt: displayPt, nativePx: native, profile: profile))
        XCTAssertEqual(w.content.width, 4096)
        XCTAssertLessThanOrEqual(w.content.width * w.content.height, QualityProfile.maxStreamPixels)
        // Balanced caps at 1920 wide.
        var q = FHVideoQuality(); q.preset = .balanced
        let b = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 0.5, height: 1)), displayPt: displayPt, nativePx: native,
                                               profile: QualityProfile.resolve(q, nativeWidth: 5120, nativeHeight: 1440, clientIsPhone: true)))
        XCTAssertEqual(b.content.width, 1920)
    }

    func testPlanWidensToWholePointsAndKeepsMarkerWidth() throws {
        let c = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0.1001, y: 0.1001, width: 0.05, height: 0.3), 100, 400), displayPt: displayPt, nativePx: native, profile: profile))
        XCTAssertEqual(c.sourcePt.minX, c.sourcePt.minX.rounded(.down))
        XCTAssertEqual(c.sourcePt.width, c.sourcePt.width.rounded())
        XCTAssertGreaterThanOrEqual(c.content.width, ViewportMarker.minWidth, "a narrow area is scaled up to carry the marker")
        XCTAssertEqual(c.content.width % 2, 0); XCTAssertEqual(c.content.height % 2, 0)
        XCTAssertEqual(c.area.minX, c.sourcePt.minX / displayPt.width, accuracy: 1e-9)
    }

    func testPlanRefusesNonsense() {
        XCTAssertNil(ViewportGate.plan(request(0, CGRect(x: 0, y: 0, width: 0.5, height: 0.5)), displayPt: displayPt, nativePx: native, profile: profile))
        XCTAssertNil(ViewportGate.plan(request(1, CGRect(x: 0.8, y: 0, width: 0.5, height: 0.5)), displayPt: displayPt, nativePx: native, profile: profile))
        XCTAssertNil(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 0.5, height: 0.5)), displayPt: .zero, nativePx: native, profile: profile))
    }

    /// The whole switch, frame by frame: nothing of the wrong area goes out.
    func testGateSendsOnlyFramesOfWhatWasAsked() throws {
        var g = ViewportGate()
        g.reset(fullFrame: full, bounds: CGRect(origin: .zero, size: displayPt))
        XCTAssertEqual(g.classify(size: full, screenRect: nil), .deliver(mark: nil, adapt: nil))

        let a = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0.25, y: 0, width: 0.5, height: 1)), displayPt: displayPt, nativePx: native, profile: profile))
        g.ask(a, now: 10)
        XCTAssertEqual(g.classify(size: full, screenRect: CGRect(origin: .zero, size: displayPt)), .drop, "whole frames still on their way")
        XCTAssertEqual(g.classify(size: a.frame, screenRect: CGRect(x: 0, y: 0, width: 1280, height: 720)), .drop, "the right size, the wrong place")
        XCTAssertEqual(g.classify(size: a.frame, screenRect: a.sourcePt), .deliver(mark: 1, adapt: a.frame), "first frame: the source switches size")
        XCTAssertEqual(g.classify(size: a.frame, screenRect: a.sourcePt), .deliver(mark: 1, adapt: nil))
        XCTAssertFalse(g.timedOut(now: 100))

        // A pan: same size, another place. Frames of the old place are dropped.
        let b = try XCTUnwrap(ViewportGate.plan(request(2, CGRect(x: 0.4, y: 0, width: 0.5, height: 1)), displayPt: displayPt, nativePx: native, profile: profile))
        XCTAssertEqual(b.frame, a.frame)
        g.ask(b, now: 20)
        XCTAssertEqual(g.classify(size: a.frame, screenRect: a.sourcePt), .deliver(mark: 1, adapt: nil),
                       "a frame of the area just left still goes out, marked as that area (no freeze mid-pan)")
        XCTAssertEqual(g.classify(size: a.frame, screenRect: a.sourcePt.offsetBy(dx: 1, dy: 0)), .drop, "one point off is another area")
        XCTAssertEqual(g.classify(size: b.frame, screenRect: b.sourcePt), .deliver(mark: 2, adapt: nil), "same size: no encoder reset")

        // Back to the whole display.
        g.ask(nil, now: 30)
        XCTAssertEqual(g.classify(size: b.frame, screenRect: b.sourcePt), .drop)
        XCTAssertEqual(g.classify(size: full, screenRect: b.sourcePt), .drop, "whole-sized but shows an area")
        XCTAssertEqual(g.classify(size: full, screenRect: CGRect(origin: .zero, size: displayPt)), .deliver(mark: nil, adapt: full))
    }

    /// Review findings: pans keep the frame size (no encoder reset), an area frame never
    /// has the whole frame's size, and the strip counts towards the pixel limit.
    func testPansKeepTheFrameSizeAndLimitsHold() throws {
        var sizes = Set<String>()
        for i in 0..<40 {
            let x = 0.1 + Double(i) * 0.0123
            let c = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: x, y: 0.1, width: 0.3712, height: 0.5534), 1800, 700),
                                                    displayPt: displayPt, nativePx: native, profile: profile))
            sizes.insert("\(c.sourcePt.size) \(c.content.width)x\(c.content.height)")
        }
        XCTAssertEqual(sizes.count, 1, "\(sizes)")
        let clash = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 1, height: 1), 4096, 1136), displayPt: displayPt,
                                                    nativePx: native, profile: profile, fullFrame: PixelSize(width: 4096, height: 1152)))
        XCTAssertNotEqual(clash.frame, PixelSize(width: 4096, height: 1152))
        let big = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 1, height: 1), 8000, 8000), displayPt: CGSize(width: 3008, height: 1692),
                                                  nativePx: PixelSize(width: 6016, height: 3384), profile: profile))
        XCTAssertLessThanOrEqual(big.frame.width * big.frame.height, QualityProfile.maxStreamPixels)
        // Narrow and deep: at least the marker's width, never refused for rounding.
        for w in stride(from: 0.02, to: 0.2, by: 0.0037) {
            let n = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0.4, y: 0.4, width: w, height: 0.1), 300, 200), displayPt: displayPt, nativePx: native, profile: profile), "\(w)")
            XCTAssertGreaterThanOrEqual(n.content.width, ViewportMarker.minWidth)
        }
    }

    func testFramesThatDontSayWhatTheyShowTurnItOff() throws {
        var g = ViewportGate()
        g.reset(fullFrame: full, bounds: CGRect(origin: .zero, size: displayPt))
        let a = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 0.5, height: 1)), displayPt: displayPt, nativePx: native, profile: profile))
        g.ask(a, now: 0)
        XCTAssertEqual(g.classify(size: a.frame, screenRect: nil), .unsupported)
        XCTAssertEqual(g.classify(size: a.frame, screenRect: .null), .unsupported)
    }

    func testScreenRectInGlobalPoints() throws {
        var g = ViewportGate()
        g.reset(fullFrame: full, bounds: CGRect(x: -2560, y: 300, width: 2560, height: 720))   // a display left of the main one
        let a = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 0.5, height: 1)), displayPt: displayPt, nativePx: native, profile: profile))
        g.ask(a, now: 0)
        XCTAssertEqual(g.classify(size: a.frame, screenRect: a.sourcePt.offsetBy(dx: -2560, dy: 300)), .deliver(mark: 1, adapt: a.frame))
    }

    func testNoFrameInTimeTimesOut() throws {
        var g = ViewportGate()
        g.reset(fullFrame: full, bounds: CGRect(origin: .zero, size: displayPt))
        let a = try XCTUnwrap(ViewportGate.plan(request(1, CGRect(x: 0, y: 0, width: 0.5, height: 1)), displayPt: displayPt, nativePx: native, profile: profile))
        g.ask(a, now: 100)
        XCTAssertFalse(g.timedOut(now: 101))
        XCTAssertTrue(g.timedOut(now: 100 + ViewportGate.firstFrameTimeout + 0.01))
        _ = g.classify(size: a.frame, screenRect: a.sourcePt)
        XCTAssertFalse(g.timedOut(now: 200), "a frame came")
    }
}
