import CoreGraphics
import FarhandCore
import Foundation

/// Zoom detail (README §6, SetViewport): when zoomed in, the host can stream just the
/// area around what is shown, at more pixels than the whole display gets. Pure math, so
/// it can be tested: when it is worth it, and which area to ask for.
///
/// Only when the host's display has noticeably more pixels in the visible part than the
/// stream brings there, and this screen can show them. A display streamed at its own
/// pixels never qualifies, so the usual path stays as it is.
public enum ZoomDetail {
    /// An area of the display (normalized, origin top-left) and its picture size.
    public struct Area: Equatable, Sendable {
        public var rect: CGRect
        public var width: Int
        public var height: Int

        public init(rect: CGRect, width: Int, height: Int) {
            self.rect = rect
            self.width = width
            self.height = height
        }

        /// Picture pixels per display width (detail), horizontally.
        var density: CGFloat { rect.width > 0 ? CGFloat(width) / rect.width : 0 }
    }

    public enum Decision: Equatable, Sendable {
        /// Stream the whole display.
        case whole
        /// The area streaming now still covers what is shown.
        case keep
        case ask(Area)
    }

    /// At least this much more detail to start, and this little to stop (no flapping).
    static let enterGain: CGFloat = 1.25
    static let exitGain: CGFloat = 1.1
    /// The area spans this much more than what is shown, so panning stays local.
    static let margin: CGFloat = 1.5
    /// Asked again before what is shown gets closer than this to the area's edge
    /// (fraction of the area).
    static let edge: CGFloat = 0.06
    /// A pan keeps the area's size while it is at least this much bigger than what is shown
    /// (more than `covers` needs: 1 / (1 - 2 x edge)).
    static let panRoom: CGFloat = 1.2
    /// Same picture size while the detail wanted stays within this factor (no encoder reset).
    static let densitySlack: CGFloat = 1.3
    static let maxWidth = QualityProfile.maxStreamWidth
    static let maxPixels = QualityProfile.maxStreamPixels

    /// How much more detail the display has to give where the viewport looks: the
    /// display's pixels, but no more than this screen shows, per stream pixel.
    public static func gain(_ v: Viewport, native: CGSize) -> CGFloat {
        guard v.remoteSize.width > 0, native.width > 0 else { return 1 }
        return min(native.width / v.remoteSize.width, v.scale * v.viewScale)
    }

    /// The part of the display on screen (normalized).
    public static func visible(_ v: Viewport) -> CGRect {
        let c = v.contentRect
        guard c.width > 0, c.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let shown = c.intersection(CGRect(origin: .zero, size: v.viewSize))
        guard !shown.isNull, shown.width > 0, shown.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: (shown.minX - c.minX) / c.width, y: (shown.minY - c.minY) / c.height,
                      width: shown.width / c.width, height: shown.height / c.height)
    }

    /// What to stream now. `current`: the area streaming (or asked for), nil for the
    /// whole display.
    public static func decide(_ v: Viewport, native: CGSize, current: Area?) -> Decision {
        let g = gain(v, native: native)
        guard g >= (current == nil ? enterGain : exitGain) else { return .whole }
        let shown = visible(v)
        // Detail wanted, in picture pixels per display width / height.
        let c = v.contentRect
        let densityX = min(native.width, c.width * v.viewScale)
        let densityY = min(native.height, c.height * v.viewScale)
        if let cur = current, cur.density > 0 {
            let ratio = densityX / cur.density
            let similar = ratio < densitySlack && ratio > 1 / densitySlack
            if similar && covers(cur.rect, shown) { return .keep }
            // Panning: the same size, moved, so the encoder carries on.
            // (Big enough to hold what is shown with the edge room `covers` wants, or the display's whole side.)
            let roomX = cur.rect.width >= min(1, shown.width * panRoom) - 0.0001
            let roomY = cur.rect.height >= min(1, shown.height * panRoom) - 0.0001
            if similar && roomX && roomY {
                let r = placed(size: cur.rect.size, around: shown)
                return r == cur.rect ? .keep : .ask(Area(rect: r, width: cur.width, height: cur.height))
            }
        }
        var size = CGSize(width: min(1, shown.width * margin), height: min(1, shown.height * margin))
        size.width = max(size.width, CGFloat(ViewportGeometry.minSide))
        size.height = max(size.height, CGFloat(ViewportGeometry.minSide))
        guard size.width < 0.97 || size.height < 0.97 else { return .whole }
        let rect = placed(size: size, around: shown)
        var w = rect.width * densityX, h = rect.height * densityY
        let s = min(1, CGFloat(maxWidth) / w, sqrt(CGFloat(maxPixels) / (w * h)))
        w *= s; h *= s
        let width = Int(w) & ~1, height = Int(h) & ~1
        guard width >= ViewportMarker.minWidth / 2, height >= 64 else { return .whole }
        // Worth it only if it still brings more detail after the caps.
        guard CGFloat(width) / rect.width / v.remoteSize.width >= exitGain else { return .whole }
        return .ask(Area(rect: rect, width: width, height: height))
    }

    /// Whether `area` holds `shown` with some room left at every edge that isn't the
    /// display's own edge.
    static func covers(_ area: CGRect, _ shown: CGRect) -> Bool {
        let ex = area.width * edge, ey = area.height * edge
        let left = area.minX <= 0.0001 ? 0 : area.minX + ex
        let top = area.minY <= 0.0001 ? 0 : area.minY + ey
        let right = area.maxX >= 0.9999 ? 1 : area.maxX - ex
        let bottom = area.maxY >= 0.9999 ? 1 : area.maxY - ey
        return shown.minX >= left - 0.0001 && shown.minY >= top - 0.0001
            && shown.maxX <= right + 0.0001 && shown.maxY <= bottom + 0.0001
    }

    /// An area of `size` centred on `shown`, moved inside the display.
    static func placed(size: CGSize, around shown: CGRect) -> CGRect {
        // Rounded so tiny pans don't ask again (1/2048 of the display), then kept inside.
        func q(_ v: CGFloat, _ side: CGFloat) -> CGFloat { min(max(0, (v * 2048).rounded() / 2048), max(0, 1 - side)) }
        return CGRect(x: q(shown.midX - size.width / 2, size.width), y: q(shown.midY - size.height / 2, size.height),
                      width: size.width, height: size.height)
    }
}
