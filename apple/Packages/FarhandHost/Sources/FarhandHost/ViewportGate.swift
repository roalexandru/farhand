import CoreGraphics
import FarhandCore
import Foundation
import QuartzCore

/// A frame size in pixels.
struct PixelSize: Equatable, Sendable {
    var width: Int
    var height: Int
}

/// Zoom detail on the host (README §6, SetViewport): which area ScreenCaptureKit is asked
/// to capture, and for each captured frame whether it may go out and with which marker.
///
/// The rule that keeps clicks where the client sees them: a frame of an area goes out
/// only if ScreenCaptureKit says it shows exactly that area (`SCStreamFrameInfo.screenRect`),
/// marked with the area's generation. Anything else in a switch (older areas, the whole
/// display after the switch was asked) is dropped, and the client keeps its last picture.
/// If frames don't say which area they show, zoom detail turns itself off.
struct ViewportGate {
    struct Config: Equatable {
        var generation: UInt8
        /// The area, normalized to the display, as captured (whole points).
        var area: CGRect
        /// `area` in the display's points (ScreenCaptureKit's sourceRect).
        var sourcePt: CGRect
        /// The area's pixels in the frame.
        var content: PixelSize
        /// content + the marker strip.
        var frame: PixelSize { PixelSize(width: content.width, height: content.height + ViewportMarker.stripRows) }
    }

    enum Verdict: Equatable {
        /// Send it; `mark`: write this generation's marker first; `adapt`: set the WebRTC
        /// source to this size first (it crops frames of another shape).
        case deliver(mark: UInt8?, adapt: PixelSize?)
        case drop
        /// Frames don't say what they show: zoom detail can't work on this Mac.
        case unsupported
    }

    /// How long an area may go without its first frame before zoom detail turns off.
    static let firstFrameTimeout: CFTimeInterval = 1.5

    /// Size of whole-display frames.
    var fullFrame = PixelSize(width: 0, height: 0)
    /// What ScreenCaptureKit was asked for; nil = the whole display.
    private(set) var current: Config?
    /// Areas asked for just before `current`, of its frame size: ScreenCaptureKit may still
    /// deliver some, and the client knows where they go (a fast pan doesn't freeze).
    private(set) var recent: [Config] = []
    static let recentKept = 3
    /// The size the WebRTC source is set to.
    var adapted = PixelSize(width: 0, height: 0)
    /// `current` was asked for then and no frame of it has gone out yet.
    private(set) var waitingSince: CFTimeInterval?
    /// The captured display's bounds in global points (screenRect may be global).
    var displayBounds: CGRect = .zero
    var displayOrigin: CGPoint { displayBounds.origin }

    /// Whole display again (session start, capture restart, quality change).
    mutating func reset(fullFrame: PixelSize, bounds: CGRect) {
        self.fullFrame = fullFrame
        adapted = fullFrame
        displayBounds = bounds
        current = nil
        recent = []
        waitingSince = nil
    }

    mutating func ask(_ config: Config?, now: CFTimeInterval) {
        if let old = current, let config, old.frame == config.frame {
            recent = Array(([old] + recent.filter { $0.frame == config.frame && $0.generation != config.generation }).prefix(Self.recentKept))
        } else {
            recent = []
        }
        current = config
        waitingSince = config == nil ? nil : now
    }

    func timedOut(now: CFTimeInterval) -> Bool {
        guard let since = waitingSince else { return false }
        return now - since > Self.firstFrameTimeout
    }

    mutating func classify(size: PixelSize, screenRect: CGRect?) -> Verdict {
        let shown = screenRect.flatMap { $0.isNull || $0.width <= 0 ? nil : $0 }
        guard let c = current else {
            guard size == fullFrame else { return .drop }
            // An area's frame of this very size still on its way is not the whole display.
            if let r = shown, displayBounds.width > 0,
               !Self.shows(r, CGRect(origin: .zero, size: displayBounds.size), origin: displayOrigin) { return .drop }
            return .deliver(mark: nil, adapt: take(size))
        }
        guard size == c.frame else { return .drop }
        guard let r = shown else { return .unsupported }
        if Self.shows(r, c.sourcePt, origin: displayOrigin) {
            waitingSince = nil
            return .deliver(mark: c.generation, adapt: take(size))
        }
        if let old = recent.first(where: { Self.shows(r, $0.sourcePt, origin: displayOrigin) }) {
            return .deliver(mark: old.generation, adapt: take(size))
        }
        return .drop
    }

    private mutating func take(_ size: PixelSize) -> PixelSize? {
        guard size != adapted else { return nil }
        adapted = size
        return size
    }

    /// Whether `screenRect` is `source` (whole display points), given in display or global
    /// points. Under half a point: areas a pan apart often differ by exactly one.
    static func shows(_ screenRect: CGRect, _ source: CGRect, origin: CGPoint) -> Bool {
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
        }
        return near(screenRect, source) || near(screenRect, source.offsetBy(dx: origin.x, dy: origin.y))
    }

    /// What to capture for a client's SetViewport (generation 1...255), or nil if it
    /// can't be done. The area becomes whole points, its size rounded (so a pan that keeps
    /// the size keeps the frame size); its pixels are the client's size, never more than
    /// the display's own pixels there nor `profile`'s limits (strip included), and at
    /// least as wide as the marker needs. `fullFrame`: an area frame never gets this size.
    static func plan(_ r: FHSetViewport, displayPt: CGSize, nativePx: PixelSize, profile: QualityProfile,
                     fullFrame: PixelSize = PixelSize(width: 0, height: 0)) -> Config? {
        guard (1...255).contains(r.generation), displayPt.width >= 1, displayPt.height >= 1,
              nativePx.width > 0, nativePx.height > 0,
              ViewportGeometry.isValidArea(x: r.x, y: r.y, width: r.width, height: r.height) else { return nil }
        let W = displayPt.width.rounded(.down), H = displayPt.height.rounded(.down)
        let pw = min(W, (CGFloat(r.width) * W).rounded()), ph = min(H, (CGFloat(r.height) * H).rounded())
        guard pw >= 16, ph >= 16 else { return nil }
        let x0 = min(max(0, (CGFloat(r.x) * W).rounded()), W - pw)
        let y0 = min(max(0, (CGFloat(r.y) * H).rounded()), H - ph)
        let source = CGRect(x: x0, y: y0, width: pw, height: ph)
        let area = CGRect(x: x0 / W, y: y0 / H, width: pw / W, height: ph / H)
        // The area's own pixels, and the most the client asked for.
        let nw = area.width * CGFloat(nativePx.width), nh = area.height * CGFloat(nativePx.height)
        let strip = CGFloat(ViewportMarker.stripRows)
        var s = min(1, CGFloat(r.widthPx) / nw, CGFloat(r.heightPx) / nh)
        s = min(s, CGFloat(profile.maxWidth) / nw)
        // w x (h + strip) within the pixel limit: s^2 nw nh + s nw strip <= max.
        let a = nw * nh, b = nw * strip, cmax = CGFloat(profile.maxPixels)
        s = min(s, (-b + sqrt(b * b + 4 * a * cmax)) / (2 * a))
        func even(_ v: CGFloat) -> Int { Int(v.rounded()) & ~1 }
        var w = max(ViewportMarker.minWidth, even(nw * s))
        // A narrow area is scaled up to the marker's width; its height follows.
        var h = w > even(nw * s) ? even(nh * CGFloat(w) / nw) : even(nh * s)
        if w == fullFrame.width && h + ViewportMarker.stripRows == fullFrame.height { h -= 2 }
        while w * (h + ViewportMarker.stripRows) > profile.maxPixels && w > ViewportMarker.minWidth { w -= 2; h = even(nh * CGFloat(w) / nw) }
        guard h >= 16, w <= 8192, h <= 8192 else { return nil }
        return Config(generation: UInt8(r.generation), area: area, sourcePt: source, content: PixelSize(width: w, height: h))
    }
}

extension ViewportGate.Config {
    var applied: FHViewportApplied {
        var a = FHViewportApplied()
        a.generation = UInt32(generation)
        a.x = Float(area.minX); a.y = Float(area.minY)
        a.width = Float(area.width); a.height = Float(area.height)
        a.widthPx = UInt32(content.width); a.heightPx = UInt32(content.height)
        return a
    }
}
