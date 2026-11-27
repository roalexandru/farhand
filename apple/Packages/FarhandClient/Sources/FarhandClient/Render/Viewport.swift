import CoreGraphics
import Foundation

/// Maps between the client view and the remote screen. Pure math so it can be tested.
///
/// - `fit`: the whole remote screen is visible, letterboxed.
/// - `actual`: one remote pixel per view pixel (1:1), panned around the cursor.
/// On top of either, `zoom` magnifies around `center` (normalized remote point).
public struct Viewport: Equatable, Sendable {
    public enum Mode: String, Sendable, CaseIterable { case fit, actual }

    public var viewSize: CGSize = .zero          // points
    public var viewScale: CGFloat = 1            // pixels per view point (backing scale)
    public var remoteSize: CGSize = .zero        // remote video pixels
    public var mode: Mode = .fit
    public var zoom: CGFloat = 1                 // 1...maxZoom on top of mode scale
    public var center = CGPoint(x: 0.5, y: 0.5)  // normalized remote point at view center

    public static let maxZoom: CGFloat = 6

    public init() {}

    /// View points per remote pixel before zoom.
    public var baseScale: CGFloat {
        guard remoteSize.width > 0, remoteSize.height > 0, viewSize.width > 0, viewSize.height > 0 else { return 1 }
        switch mode {
        case .fit: return min(viewSize.width / remoteSize.width, viewSize.height / remoteSize.height)
        case .actual: return 1 / viewScale
        }
    }

    public var scale: CGFloat { baseScale * zoom }

    /// Size of the remote image on screen, in view points.
    public var contentSize: CGSize { CGSize(width: remoteSize.width * scale, height: remoteSize.height * scale) }

    /// The rect (view points) where the remote image is drawn.
    public var contentRect: CGRect {
        let size = contentSize
        var origin = CGPoint(x: viewSize.width / 2 - center.x * size.width, y: viewSize.height / 2 - center.y * size.height)
        // Center on any axis where content is smaller than the view.
        if size.width <= viewSize.width { origin.x = (viewSize.width - size.width) / 2 }
        if size.height <= viewSize.height { origin.y = (viewSize.height - size.height) / 2 }
        return CGRect(origin: origin, size: size)
    }

    /// View point -> normalized remote point (clamped to 0...1).
    public func remotePoint(fromView p: CGPoint) -> CGPoint {
        let r = contentRect
        guard r.width > 0, r.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: min(1, max(0, (p.x - r.minX) / r.width)), y: min(1, max(0, (p.y - r.minY) / r.height)))
    }

    /// Normalized remote point -> view point.
    public func viewPoint(fromRemote n: CGPoint) -> CGPoint {
        let r = contentRect
        return CGPoint(x: r.minX + n.x * r.width, y: r.minY + n.y * r.height)
    }

    /// Whether a view point lands on the remote image (not the letterbox).
    public func containsView(_ p: CGPoint) -> Bool { contentRect.contains(p) }

    /// Keeps `center` such that the content covers the view where it can.
    public mutating func clampCenter() {
        let size = contentSize
        guard size.width > 0, size.height > 0 else { return }
        let halfW = viewSize.width / 2 / size.width
        let halfH = viewSize.height / 2 / size.height
        center.x = halfW >= 0.5 ? 0.5 : min(1 - halfW, max(halfW, center.x))
        center.y = halfH >= 0.5 ? 0.5 : min(1 - halfH, max(halfH, center.y))
    }

    /// Zoom by `factor` keeping the remote point under `anchor` (view point) fixed.
    public mutating func zoom(by factor: CGFloat, anchor: CGPoint) {
        let before = remotePoint(fromView: anchor)
        zoom = min(Self.maxZoom, max(1, zoom * factor))
        let size = contentSize
        guard size.width > 0, size.height > 0 else { return }
        center.x = before.x - (anchor.x - viewSize.width / 2) / size.width
        center.y = before.y - (anchor.y - viewSize.height / 2) / size.height
        clampCenter()
    }

    /// Pan by a view-space delta.
    public mutating func pan(by d: CGVector) {
        let size = contentSize
        guard size.width > 0, size.height > 0 else { return }
        center.x -= d.dx / size.width
        center.y -= d.dy / size.height
        clampCenter()
    }

    /// When zoomed, scroll so the remote cursor stays inside the middle of the view
    /// (pinch zoom "following the cursor").
    public mutating func follow(cursor n: CGPoint, margin: CGFloat = 0.2) {
        let size = contentSize
        guard size.width > viewSize.width || size.height > viewSize.height else { return }
        let p = viewPoint(fromRemote: n)
        let mx = viewSize.width * margin, my = viewSize.height * margin
        var dx: CGFloat = 0, dy: CGFloat = 0
        if p.x < mx { dx = mx - p.x } else if p.x > viewSize.width - mx { dx = (viewSize.width - mx) - p.x }
        if p.y < my { dy = my - p.y } else if p.y > viewSize.height - my { dy = (viewSize.height - my) - p.y }
        if dx != 0 || dy != 0 { pan(by: CGVector(dx: dx, dy: dy)) }
    }

    /// Normalized texture rect + NDC transform for the Metal renderer:
    /// returns (scaleX, scaleY, offsetX, offsetY) mapping a unit quad [-1,1] to the content rect.
    public var ndcTransform: (Float, Float, Float, Float) {
        let r = contentRect
        guard viewSize.width > 0, viewSize.height > 0 else { return (1, 1, 0, 0) }
        let sx = Float(r.width / viewSize.width)
        let sy = Float(r.height / viewSize.height)
        let ox = Float((r.midX / viewSize.width) * 2 - 1)
        let oy = Float(1 - (r.midY / viewSize.height) * 2)
        return (sx, sy, ox, oy)
    }
}
