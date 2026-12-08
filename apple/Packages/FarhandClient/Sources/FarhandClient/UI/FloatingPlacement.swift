import CoreGraphics
import Foundation

/// Where a floating control (the iPhone session bar) sits, as fractions of the room it has
/// to move in: x 0 = against the left margin, 1 = against the right; y 0 = top, 1 = bottom.
///
/// Fractions of the free room, not of the screen, so the control always stays whole on
/// screen: through rotation, the keyboard coming up (less height) and the bar growing from
/// collapsed to expanded (less width). 0.5 is centred whatever the sizes.
public struct FloatingPlacement: Equatable, Sendable {
    public var x: CGFloat
    public var y: CGFloat

    public init(x: CGFloat, y: CGFloat) {
        self.x = min(1, max(0, x.isFinite ? x : 0.5))
        self.y = min(1, max(0, y.isFinite ? y : 1))
    }

    /// Bottom centre: where the bar sits until someone moves it.
    public static let standard = FloatingPlacement(x: 0.5, y: 1)
    /// Space kept between the control and the container's edges.
    public static let margin: CGFloat = 10
    /// A release this close to the centre line or the bottom edge lands exactly on it.
    public static let snapDistance: CGFloat = 24

    /// The room the centre of an `item` can move in.
    static func range(container: CGSize, item: CGSize) -> (x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) {
        func span(_ length: CGFloat, _ size: CGFloat) -> ClosedRange<CGFloat> {
            let lo = size / 2 + margin, hi = length - size / 2 - margin
            // Too small to keep the margin: centre it.
            return hi >= lo ? lo...hi : (length / 2)...(length / 2)
        }
        return (span(container.width, item.width), span(container.height, item.height))
    }

    /// The item's centre in container coordinates.
    public func center(in container: CGSize, item: CGSize) -> CGPoint {
        let r = Self.range(container: container, item: item)
        return CGPoint(x: r.x.lowerBound + (r.x.upperBound - r.x.lowerBound) * x,
                       y: r.y.lowerBound + (r.y.upperBound - r.y.lowerBound) * y)
    }

    /// `point` kept inside the room (while dragging: the bar never leaves the screen).
    public static func clamp(_ point: CGPoint, container: CGSize, item: CGSize) -> CGPoint {
        let r = range(container: container, item: item)
        return CGPoint(x: min(r.x.upperBound, max(r.x.lowerBound, point.x)),
                       y: min(r.y.upperBound, max(r.y.lowerBound, point.y)))
    }

    /// The placement that puts the item's centre at `point` (kept inside), no snapping.
    public static func at(_ point: CGPoint, container: CGSize, item: CGSize) -> FloatingPlacement {
        let r = range(container: container, item: item)
        let p = clamp(point, container: container, item: item)
        func fraction(_ v: CGFloat, _ s: ClosedRange<CGFloat>) -> CGFloat {
            let w = s.upperBound - s.lowerBound
            return w > 0 ? (v - s.lowerBound) / w : 0.5
        }
        return FloatingPlacement(x: fraction(p.x, r.x), y: fraction(p.y, r.y))
    }

    /// The placement for a control released with its centre at `point`, snapped to the
    /// centre line and the bottom edge when close.
    public static func released(at point: CGPoint, container: CGSize, item: CGSize) -> FloatingPlacement {
        let r = range(container: container, item: item)
        let p = clamp(point, container: container, item: item)
        var placed = at(p, container: container, item: item)
        if abs(p.x - (r.x.lowerBound + r.x.upperBound) / 2) <= snapDistance { placed.x = 0.5 }
        if r.y.upperBound - p.y <= snapDistance { placed.y = 1 }
        return placed
    }

    /// After the item changed width (collapsed, expanded, a button came or went): keeps its
    /// trailing edge, where the collapse button is, under the finger that tapped it. A
    /// centred item stays centred.
    public func keepingTrailingEdge(container: CGSize, from old: CGSize, to new: CGSize) -> FloatingPlacement {
        guard x != 0.5, old.width != new.width, old.width > 0, new.width > 0 else { return self }
        let c = center(in: container, item: old)
        let moved = Self.at(CGPoint(x: c.x + old.width / 2 - new.width / 2, y: c.y), container: container, item: new)
        return FloatingPlacement(x: moved.x, y: y)
    }

    /// Kept in UserDefaults as "x,y".
    public var stored: String { String(format: "%.4f,%.4f", Double(x), Double(y)) }

    public init(stored: String) {
        let parts = stored.split(separator: ",").compactMap { Double($0) }
        self = parts.count == 2 ? FloatingPlacement(x: CGFloat(parts[0]), y: CGFloat(parts[1])) : .standard
    }
}
