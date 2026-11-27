import CoreGraphics
import FarhandCore
import Foundation

/// What the gesture interpreter wants done.
public enum PointerAction: Equatable {
    case move(CGPoint)                                        // normalized remote cursor
    case button(FHMouseButton, down: Bool, at: CGPoint, clickCount: UInt32)
    case scroll(dx: CGFloat, dy: CGFloat, phase: FHScrollPhase)
    case viewportChanged
}

/// Turns raw multi-touch samples into remote pointer actions. Pure and time-driven,
/// so every gesture is unit tested without UIKit.
///
/// Trackpad mode: 1-finger move (accelerated), tap = click, 2-finger tap = right click,
/// 2-finger drag = scroll, double-tap-and-hold = drag, pinch = zoom around the cursor.
/// Touch mode: the remote cursor jumps to the finger; tap = click, drag = drag,
/// long-press = right click, 2-finger scroll and pinch as above.
public struct TrackpadInterpreter {
    public enum Mode: String, Sendable, CaseIterable { case trackpad, touch }

    public struct Tuning: Sendable {
        public var tapMaxDuration: TimeInterval = 0.25
        public var tapSlop: CGFloat = 10           // points
        public var doubleTapWindow: TimeInterval = 0.3
        public var longPress: TimeInterval = 0.55
        public var pinchThreshold: CGFloat = 0.12  // spread ratio change
        public var scrollThreshold: CGFloat = 6
        public var pointsPerPixel: CGFloat = 0.5   // base: 1 pt of finger ≈ 2 remote px
        public var scrollGain: CGFloat = 1.6
        public init() {}
    }

    public var mode: Mode = .trackpad
    public var tuning = Tuning()
    public var viewport = Viewport()
    public private(set) var cursor = CGPoint(x: 0.5, y: 0.5)

    private enum Gesture { case none, pending, moving, dragArmed, dragging, scrolling, pinching, longPressed }
    private var gesture: Gesture = .none
    private var maxFingers = 0
    private var fingers = 0
    private var startTime: TimeInterval = 0
    private var startCentroid: CGPoint = .zero
    private var lastCentroid: CGPoint = .zero
    private var lastTime: TimeInterval = 0
    private var startSpread: CGFloat = 0
    private var lastSpread: CGFloat = 0
    private var travelled: CGFloat = 0
    private var lastTapEnd: TimeInterval = -10
    private var lastTapPoint: CGPoint = .zero
    private var tapCount: UInt32 = 0
    private var scrollVelocity = CGVector.zero      // points/s, for momentum
    private var momentumLast: TimeInterval?

    public init() {}

    public mutating func setCursor(_ p: CGPoint) { cursor = CGPoint(x: min(1, max(0, p.x)), y: min(1, max(0, p.y))) }

    // MARK: - input

    /// Touches changed. `points` are all current touches in view coordinates.
    public mutating func touches(_ points: [CGPoint], time t: TimeInterval) -> [PointerAction] {
        guard !points.isEmpty else { return end(time: t) }
        let c = Self.centroid(points)
        let spread = Self.spread(points)
        var out: [PointerAction] = []

        if gesture == .none {
            begin(points.count, c, spread, t)
            if mode == .touch, points.count == 1 {
                setCursor(viewport.remotePoint(fromView: c))
                out.append(.move(cursor))
            }
            return out
        }

        // Finger count changed mid-gesture: rebase so the centroid jump isn't a move.
        if points.count != fingers {
            if gesture == .scrolling, points.count < 2 { out.append(.scroll(dx: 0, dy: 0, phase: .ended)); gesture = .moving }
            if gesture == .pinching, points.count < 2 { gesture = .moving }
            fingers = points.count
            maxFingers = max(maxFingers, fingers)
            lastCentroid = c
            startSpread = spread
            lastSpread = spread
            lastTime = t
            return out
        }

        let d = CGVector(dx: c.x - lastCentroid.x, dy: c.y - lastCentroid.y)
        travelled += hypot(d.dx, d.dy)
        let dt = max(t - lastTime, 1.0 / 240)
        defer { lastCentroid = c; lastTime = t; lastSpread = spread }

        if fingers >= 2 {
            let ratio = startSpread > 0 ? spread / startSpread : 1
            if gesture == .pending || gesture == .moving {
                if abs(ratio - 1) > tuning.pinchThreshold { gesture = .pinching }
                else if travelled > tuning.scrollThreshold { gesture = .scrolling; out.append(.scroll(dx: 0, dy: 0, phase: .began)) }
            }
            switch gesture {
            case .pinching:
                if lastSpread > 0 {
                    let anchor = mode == .trackpad ? viewport.viewPoint(fromRemote: cursor) : c
                    viewport.zoom(by: spread / lastSpread, anchor: anchor)
                    // Two-finger pan while zoomed.
                    viewport.pan(by: d)
                    out.append(.viewportChanged)
                }
            case .scrolling:
                // Natural scrolling: content follows the fingers (finger up => content down => +dy).
                let sx = -d.dx * tuning.scrollGain, sy = -d.dy * tuning.scrollGain
                scrollVelocity = CGVector(dx: scrollVelocity.dx * 0.6 + sx / dt * 0.4, dy: scrollVelocity.dy * 0.6 + sy / dt * 0.4)
                out.append(.scroll(dx: sx, dy: sy, phase: .changed))
            default: break
            }
            return out
        }

        // One finger.
        switch mode {
        case .trackpad:
            if gesture == .pending, travelled > tuning.tapSlop { gesture = .moving }
            if gesture == .dragArmed, travelled > tuning.tapSlop {
                gesture = .dragging
                out.append(.button(.left, down: true, at: cursor, clickCount: 1))
            }
            if gesture == .moving || gesture == .dragging || gesture == .pending {
                let speed = hypot(d.dx, d.dy) / dt
                let gain = 1 + min(speed / 700, 2.5)
                let ppp = tuning.pointsPerPixel * max(viewport.zoom, 1)
                let w = max(viewport.remoteSize.width, 1), h = max(viewport.remoteSize.height, 1)
                let before = cursor
                setCursor(CGPoint(x: cursor.x + d.dx * gain / ppp / w, y: cursor.y + d.dy * gain / ppp / h))
                if cursor != before {
                    out.append(.move(cursor))
                    if viewport.zoom > 1 { let v = viewport; viewport.follow(cursor: cursor); if v != viewport { out.append(.viewportChanged) } }
                }
            }
        case .touch:
            if gesture == .pending, travelled > tuning.tapSlop {
                gesture = .dragging
                out.append(.button(.left, down: true, at: cursor, clickCount: 1))
            }
            if gesture == .dragging || gesture == .pending {
                setCursor(viewport.remotePoint(fromView: c))
                out.append(.move(cursor))
            }
        }
        return out
    }

    /// True while scroll momentum is still being emitted (keep the display link running).
    public var isAnimating: Bool { momentumLast != nil || (mode == .touch && gesture == .pending) }

    /// Call periodically (display link) for time-based gestures (long press, scroll momentum).
    public mutating func tick(time t: TimeInterval) -> [PointerAction] {
        if let last = momentumLast {
            let dt = max(t - last, 0)
            momentumLast = t
            let decay = pow(0.05, dt) // ~95% of speed lost per second
            scrollVelocity = CGVector(dx: scrollVelocity.dx * decay, dy: scrollVelocity.dy * decay)
            if hypot(scrollVelocity.dx, scrollVelocity.dy) < 30 {
                momentumLast = nil
                scrollVelocity = .zero
                return []
            }
            return [.scroll(dx: scrollVelocity.dx * dt, dy: scrollVelocity.dy * dt, phase: .momentum)]
        }
        guard mode == .touch, gesture == .pending, maxFingers == 1, t - startTime >= tuning.longPress else { return [] }
        gesture = .longPressed
        return [.button(.right, down: true, at: cursor, clickCount: 1), .button(.right, down: false, at: cursor, clickCount: 1)]
    }

    /// All fingers lifted.
    public mutating func end(time t: TimeInterval) -> [PointerAction] {
        defer { gesture = .none; fingers = 0; maxFingers = 0 }
        let duration = t - startTime
        let isTap = duration <= tuning.tapMaxDuration && travelled <= tuning.tapSlop
        switch gesture {
        case .scrolling:
            if hypot(scrollVelocity.dx, scrollVelocity.dy) > 150, t - lastTime < 0.08 { momentumLast = t } else { scrollVelocity = .zero }
            return [.scroll(dx: 0, dy: 0, phase: .ended)]
        case .dragging:
            lastTapEnd = -10
            return [.button(.left, down: false, at: cursor, clickCount: 1)]
        case .pending where maxFingers >= 2 && isTap:
            lastTapEnd = -10
            return click(.right, count: 1)
        case .pending where maxFingers == 1 && isTap, .dragArmed where isTap:
            let double = t - lastTapEnd <= tuning.doubleTapWindow + tuning.tapMaxDuration && hypot(lastTapPoint.x - startCentroid.x, lastTapPoint.y - startCentroid.y) < 40
            tapCount = double ? min(tapCount + 1, 3) : 1
            lastTapEnd = t
            lastTapPoint = startCentroid
            return click(.left, count: tapCount)
        default:
            return []
        }
    }

    // MARK: - helpers

    private mutating func begin(_ n: Int, _ c: CGPoint, _ spread: CGFloat, _ t: TimeInterval) {
        fingers = n
        maxFingers = n
        startTime = t
        lastTime = t
        startCentroid = c
        lastCentroid = c
        startSpread = spread
        lastSpread = spread
        travelled = 0
        momentumLast = nil       // a new touch stops momentum
        scrollVelocity = .zero
        // Second touch shortly after a tap = possible tap-and-hold drag (trackpad mode).
        gesture = (mode == .trackpad && n == 1 && t - lastTapEnd <= tuning.doubleTapWindow) ? .dragArmed : .pending
    }

    private func click(_ b: FHMouseButton, count: UInt32) -> [PointerAction] {
        [.button(b, down: true, at: cursor, clickCount: count), .button(b, down: false, at: cursor, clickCount: count)]
    }

    static func centroid(_ p: [CGPoint]) -> CGPoint {
        let s = p.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: s.x / CGFloat(p.count), y: s.y / CGFloat(p.count))
    }

    static func spread(_ p: [CGPoint]) -> CGFloat {
        guard p.count >= 2 else { return 0 }
        let c = centroid(p)
        return p.reduce(0) { $0 + hypot($1.x - c.x, $1.y - c.y) } / CGFloat(p.count)
    }
}

public extension PointerAction {
    /// The data-channel message for an action (nil for viewport-only changes).
    /// Moves go on the unreliable channel; everything else on the reliable one.
    var channelMessage: (message: FHChannelMessage, reliable: Bool)? {
        switch self {
        case .move: nil // ClientSession.move handles sequencing
        case let .button(b, down, at, count): (Channel.button(b, down: down, x: Float(at.x), y: Float(at.y), clickCount: count), true)
        case let .scroll(dx, dy, phase): (Channel.scroll(dx: Float(dx), dy: Float(dy), phase: phase), true)
        case .viewportChanged: nil
        }
    }
}
