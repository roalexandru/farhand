import CoreGraphics
import CoreVideo
import FarhandCore
import XCTest
@preconcurrency import WebRTC
@testable import FarhandClient

/// The planner: when zoom detail is worth it, and which area.
final class ZoomDetailPlanTests: XCTestCase {
    /// An iPhone in landscape (852x393 pt, 3x) showing the 32:9 monitor streamed at 4096x1152.
    private func phone(zoom: CGFloat, center: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> Viewport {
        var v = Viewport()
        v.viewSize = CGSize(width: 852, height: 393)
        v.viewScale = 3
        v.remoteSize = CGSize(width: 4096, height: 1152)
        v.zoom = 1
        v.zoom(by: zoom, anchor: CGPoint(x: 426, y: 196))
        v.center = center
        v.clampCenter()
        return v
    }
    private let ultrawide = CGSize(width: 5120, height: 1440)

    func testDisplayStreamedAtItsOwnPixelsNeverQualifies() {
        var v = phone(zoom: 6)
        v.remoteSize = CGSize(width: 1920, height: 1080)
        XCTAssertEqual(ZoomDetail.decide(v, native: CGSize(width: 1920, height: 1080), current: nil), .whole)
    }

    func testUnzoomedStaysWhole() {
        XCTAssertEqual(ZoomDetail.decide(phone(zoom: 1), native: ultrawide, current: nil), .whole,
                       "the phone shows fewer pixels than the stream has")
    }

    func testZoomedInAsksForTheAreaWithAMargin() throws {
        let v = phone(zoom: 4)
        guard case .ask(let a) = ZoomDetail.decide(v, native: ultrawide, current: nil) else { return XCTFail("should ask") }
        let shown = ZoomDetail.visible(v)
        XCTAssertTrue(a.rect.contains(shown), "covers what is shown")
        XCTAssertEqual(a.rect.width, min(1, shown.width * ZoomDetail.margin), accuracy: 0.001)
        // Detail: more picture pixels per display width than the 4096-wide stream.
        XCTAssertGreaterThanOrEqual(CGFloat(a.width) / a.rect.width / 4096, ZoomDetail.enterGain)
        XCTAssertLessThanOrEqual(CGFloat(a.width) / a.rect.width, 5120 + 1, "never more than the display's own pixels")
        XCTAssertEqual(a.width % 2, 0); XCTAssertEqual(a.height % 2, 0)
    }

    func testSmallPanKeepsTheAreaAndBigPanMovesIt() throws {
        let v = phone(zoom: 4)
        guard case .ask(let a) = ZoomDetail.decide(v, native: ultrawide, current: nil) else { return XCTFail() }
        var nudged = v
        nudged.pan(by: CGVector(dx: -10, dy: 0))
        XCTAssertEqual(ZoomDetail.decide(nudged, native: ultrawide, current: a), .keep)
        var moved = v
        moved.pan(by: CGVector(dx: -600, dy: 0))
        guard case .ask(let b) = ZoomDetail.decide(moved, native: ultrawide, current: a) else { return XCTFail("should move") }
        XCTAssertEqual(b.width, a.width); XCTAssertEqual(b.height, a.height)
        XCTAssertEqual(b.rect.size, a.rect.size, "a pan keeps the size: no encoder reset")
        XCTAssertTrue(b.rect.contains(ZoomDetail.visible(moved)))
    }

    func testZoomChangesAndZoomOut() throws {
        guard case .ask(let a) = ZoomDetail.decide(phone(zoom: 3), native: ultrawide, current: nil) else { return XCTFail() }
        // Deeper: the area already has the display's own detail and still covers the view.
        XCTAssertEqual(ZoomDetail.decide(phone(zoom: 6), native: ultrawide, current: a), .keep)
        // Further out: the area is too small for what is shown, a bigger one.
        guard case .ask(let b) = ZoomDetail.decide(phone(zoom: 2.2), native: ultrawide, current: a) else { return XCTFail() }
        XCTAssertGreaterThan(b.rect.width, a.rect.width)
        XCTAssertEqual(ZoomDetail.decide(phone(zoom: 1), native: ultrawide, current: b), .whole)
    }

    func testHysteresis() {
        // Gain between exit and enter: stays as it is.
        var v = phone(zoom: 1)
        v.viewScale = 1
        v.zoom = 1.18 / (v.baseScale)        // scale*viewScale ≈ 1.18
        v.clampCenter()
        let gain = ZoomDetail.gain(v, native: ultrawide)
        XCTAssertTrue(gain > ZoomDetail.exitGain && gain < ZoomDetail.enterGain, "\(gain)")
        XCTAssertEqual(ZoomDetail.decide(v, native: ultrawide, current: nil), .whole)
        let cur = ZoomDetail.Area(rect: ZoomDetail.visible(v).insetBy(dx: -0.01, dy: -0.01).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)),
                                  width: 3000, height: 800)
        XCTAssertNotEqual(ZoomDetail.decide(v, native: ultrawide, current: cur), .whole)
    }

    func testAreaStaysInsideTheDisplay() {
        for c in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0)] {
            guard case .ask(let a) = ZoomDetail.decide(phone(zoom: 5, center: c), native: ultrawide, current: nil) else { return XCTFail() }
            XCTAssertGreaterThanOrEqual(a.rect.minX, 0); XCTAssertGreaterThanOrEqual(a.rect.minY, 0)
            XCTAssertLessThanOrEqual(a.rect.maxX, 1.0001); XCTAssertLessThanOrEqual(a.rect.maxY, 1.0001)
            XCTAssertTrue(ViewportGeometry.isValidArea(x: Float(a.rect.minX), y: Float(a.rect.minY), width: Float(a.rect.width), height: Float(a.rect.height)))
        }
    }
}

/// The renderer: an area is drawn exactly where it is, never its marker, and a frame of
/// an unknown area is never drawn.
final class ZoomDetailRendererTests: XCTestCase {
    /// Review: a marked frame is never whole; while an area is asked for, an unmarked frame
    /// of another shape is skipped rather than stretched over the display.
    func testClassifyNeverTakesAreaFramesForWhole() {
        let area = ZoomDetail.Area(rect: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3), width: 960, height: 432)
        let areas: [UInt8: ZoomDetail.Area] = [3: area]
        let whole = CGSize(width: 1280, height: 720)
        XCTAssertEqual(FarhandVideoView.classify(width: 960, height: 448, marker: 9, areas: areas), .skip, "unknown generation")
        XCTAssertEqual(FarhandVideoView.classify(width: 1280, height: 720, marker: 3, areas: areas), .skip, "marked but the wrong size")
        XCTAssertEqual(FarhandVideoView.classify(width: 960, height: 448, marker: 3, areas: areas), .area(area, 3))
        XCTAssertEqual(FarhandVideoView.classify(width: 960, height: 448, marker: nil, areas: areas), .skip)
        XCTAssertEqual(FarhandVideoView.classify(width: 1000, height: 700, marker: nil, areas: [:], wholeShape: whole), .skip)
        XCTAssertEqual(FarhandVideoView.classify(width: 1920, height: 1080, marker: nil, areas: [:], wholeShape: whole), .whole, "same shape, new quality")
        XCTAssertEqual(FarhandVideoView.classify(width: 1000, height: 700, marker: nil, areas: [:]), .whole, "nothing asked: any whole size")
    }

    private func nv12(_ w: Int, _ h: Int, y: UInt8, marker: UInt8? = nil) -> RTCVideoFrame {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attrs, &pb)
        let b = pb!
        CVPixelBufferLockBaseAddress(b, [])
        memset(CVPixelBufferGetBaseAddressOfPlane(b, 0)!, Int32(y), CVPixelBufferGetBytesPerRowOfPlane(b, 0) * h)
        memset(CVPixelBufferGetBaseAddressOfPlane(b, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(b, 1) * h / 2)
        CVPixelBufferUnlockBaseAddress(b, [])
        if let marker { ViewportMarker.write(marker, into: b) }
        return RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: b), rotation: ._0, timeStampNs: 0)
    }

    func testClassify() {
        let a = ZoomDetail.Area(rect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), width: 1280, height: 720)
        let areas: [UInt8: ZoomDetail.Area] = [4: a]
        XCTAssertEqual(FarhandVideoView.classify(width: 1280, height: 736, marker: 4, areas: areas), .area(a, 4))
        XCTAssertEqual(FarhandVideoView.classify(width: 1280, height: 736, marker: 5, areas: areas), .skip, "area not known yet")
        XCTAssertEqual(FarhandVideoView.classify(width: 1280, height: 736, marker: nil, areas: areas), .skip, "an area's size, no marker")
        XCTAssertEqual(FarhandVideoView.classify(width: 1280, height: 720, marker: 4, areas: areas), .skip, "marker but the wrong size")
        XCTAssertEqual(FarhandVideoView.classify(width: 4096, height: 1152, marker: nil, areas: areas), .whole)
    }

    func testAreaTransformMapsTheQuadOntoTheArea() {
        // The whole picture fills the view (1, 1, 0, 0): the area (0.5, 0, 0.5, 0.5) is
        // the top-right quarter, NDC x 0...1, y 0...1.
        let t = FarhandVideoView.areaTransform((1, 1, 0, 0), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        XCTAssertEqual(t.0, 0.5); XCTAssertEqual(t.1, 0.5); XCTAssertEqual(t.2, 0.5); XCTAssertEqual(t.3, 0.5)
    }

    @MainActor
    func testDrawsTheAreaOverTheWholeFrame() throws {
        let v = FarhandVideoView()
        try XCTSkipIf(v.device == nil, "no Metal device")
        v.renderFrame(nv12(1280, 720, y: 60))                                  // whole display, dark grey
        let area = ZoomDetail.Area(rect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), width: 640, height: 360)
        v.setArea(area, generation: 7)
        v.renderFrame(nv12(640, 376, y: 220, marker: 7))                        // the bottom-right quarter, light
        let px = try XCTUnwrap(v.renderOffscreen(width: 128, height: 72))
        func luma(_ x: Int, _ y: Int) -> Int { Int(px[(y * 128 + x) * 4 + 1]) }
        XCTAssertLessThan(luma(20, 20), 80, "outside the area: the whole frame")
        XCTAssertLessThan(luma(100, 20), 80)
        XCTAssertGreaterThan(luma(100, 54), 200, "inside the area: the area")
        XCTAssertGreaterThan(luma(70, 40), 200, "the area's corner sits at the middle")
        XCTAssertLessThan(luma(60, 32), 80)
        // The last row of the area is the area, not the marker's black and white cells.
        for x in 64..<128 { XCTAssertGreaterThan(luma(x, 71), 200, "column \(x) of the bottom row") }
    }

    @MainActor
    func testUnknownAreaIsSkippedAndWholeFrameClearsTheArea() throws {
        let v = FarhandVideoView()
        try XCTSkipIf(v.device == nil, "no Metal device")
        v.renderFrame(nv12(1280, 720, y: 60))
        v.setArea(ZoomDetail.Area(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), width: 640, height: 360), generation: 1)
        v.renderFrame(nv12(640, 376, y: 220, marker: 2))                        // generation 2: not known
        XCTAssertEqual(v.framesSkipped, 1)
        var px = try XCTUnwrap(v.renderOffscreen(width: 128, height: 72))
        XCTAssertLessThan(Int(px[(10 * 128 + 10) * 4 + 1]), 80, "nothing of the unknown area drawn")
        v.renderFrame(nv12(640, 376, y: 220, marker: 1))
        px = try XCTUnwrap(v.renderOffscreen(width: 128, height: 72))
        XCTAssertGreaterThan(Int(px[(10 * 128 + 10) * 4 + 1]), 200)
        v.renderFrame(nv12(1280, 720, y: 60))                                  // whole again
        px = try XCTUnwrap(v.renderOffscreen(width: 128, height: 72))
        XCTAssertLessThan(Int(px[(10 * 128 + 10) * 4 + 1]), 80, "the area is gone with a whole frame")
        XCTAssertEqual(v.videoSize == .zero || v.videoSize == CGSize(width: 1280, height: 720), true)
    }
}

/// The session side: asks, registers, falls back.
@MainActor
final class ZoomDetailControllerTests: XCTestCase {
    private var sent: [FHChannelMessage] = []
    private func controller() -> (ZoomDetailController, FarhandVideoView) {
        let v = FarhandVideoView()
        let c = ZoomDetailController(renderer: v) { [weak self] m in self?.sent.append(m) }
        c.available = true
        return (c, v)
    }
    private func zoomed(_ z: CGFloat = 4) -> Viewport {
        var v = Viewport()
        v.viewSize = CGSize(width: 852, height: 393); v.viewScale = 3
        v.remoteSize = CGSize(width: 4096, height: 1152)
        v.zoom(by: z, anchor: CGPoint(x: 426, y: 196))
        return v
    }
    private let native = CGSize(width: 5120, height: 1440)
    private var asks: [FHSetViewport] { sent.compactMap { if case .setViewport(let v)? = $0.kind { v } else { nil } } }

    func testAsksAfterTheZoomSettlesThenFallsBackIfNothingShows() async throws {
        let (c, _) = controller()
        var fallbacks = 0
        c.onFallback = { fallbacks += 1 }
        c.update(zoomed(), native: native)
        XCTAssertTrue(asks.isEmpty, "waits for the zoom to settle")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(asks.count, 1)
        XCTAssertEqual(asks[0].generation, 1)
        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertFalse(c.refused, "no answer yet: the host may still be restarting")
        let ask = asks[0]
        var a = FHViewportApplied()
        a.generation = ask.generation; a.x = ask.x; a.y = ask.y; a.width = ask.width; a.height = ask.height
        a.widthPx = ask.widthPx; a.heightPx = ask.heightPx
        c.applied(a)
        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertTrue(c.refused, "answered but no frame within 2 s")
        XCTAssertEqual(asks.last?.generation, 0, "back to the whole display")
        XCTAssertEqual(fallbacks, 1)
        let n = asks.count
        c.update(zoomed(5), native: native)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(asks.count, n, "never again this session")
    }

    func testShowsThenGoesWholeOnZoomOut() async throws {
        let (c, _) = controller()
        var firsts = 0
        c.onFirstShown = { firsts += 1 }
        c.update(zoomed(), native: native)
        try await Task.sleep(for: .milliseconds(400))
        let ask = try XCTUnwrap(asks.last)
        var a = FHViewportApplied()
        a.generation = ask.generation; a.x = ask.x; a.y = ask.y; a.width = ask.width; a.height = ask.height
        a.widthPx = ask.widthPx; a.heightPx = ask.heightPx
        c.applied(a)
        c.areaDrawn(UInt8(ask.generation))
        XCTAssertEqual(firsts, 1)
        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertFalse(c.refused, "it showed: no fallback")
        var whole = Viewport()
        whole.viewSize = CGSize(width: 852, height: 393); whole.viewScale = 3; whole.remoteSize = CGSize(width: 4096, height: 1152)
        c.update(whole, native: native)
        XCTAssertEqual(asks.last?.generation, 0)
        XCTAssertNil(c.asked)
    }

    func testHostRefusalStopsItAndHostResetAsksAgain() async throws {
        let (c, _) = controller()
        c.update(zoomed(), native: native)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(asks.count, 1)
        c.applied(FHViewportApplied())            // capture restarted: whole, not refused
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(asks.count, 2, "asked again")
        var refused = FHViewportApplied(); refused.refused = true
        c.applied(refused)
        XCTAssertTrue(c.refused)
    }

    func testOffWhenTheHostDoesntOfferIt() async throws {
        let (c, _) = controller()
        c.available = false
        c.update(zoomed(), native: native)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(asks.isEmpty)
    }

    func testIgnoresAnInvalidApplied() {
        let (c, v) = controller()
        var a = FHViewportApplied(); a.generation = 3; a.x = .nan; a.width = 0.5; a.height = 0.5; a.widthPx = 640; a.heightPx = 360
        c.applied(a)
        v.renderFrame(nil)
        XCTAssertEqual(v.framesSkipped, 0)
    }
}
