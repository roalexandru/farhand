import CoreGraphics
import FarhandCore
import Foundation

/// What resolution the client wants the remote display at (README §6, SetResolution).
/// The default is the Mac's own: nothing is sent and the host's display stays as it is.
public enum ResolutionChoice: Equatable, Hashable, Sendable {
    /// The Mac's own resolution (default).
    case host
    /// The listed mode that best fits this device's screen or window.
    case fit
    /// One listed mode.
    case mode(width: Int, height: Int, hidpi: Bool)

    public init(_ m: FHDisplayMode) {
        self = .mode(width: Int(m.widthPt), height: Int(m.heightPt), hidpi: m.hidpi)
    }

    /// Stored per host: "host", "fit" or "1280x800" / "1280x800@2x".
    public var stored: String {
        switch self {
        case .host: "host"
        case .fit: "fit"
        case let .mode(w, h, hidpi): "\(w)x\(h)\(hidpi ? "@2x" : "")"
        }
    }

    public init(stored: String?) {
        switch stored {
        case "fit": self = .fit
        case let s? where s.contains("x"):
            let hidpi = s.hasSuffix("@2x")
            let parts = s.replacingOccurrences(of: "@2x", with: "").split(separator: "x").compactMap { Int($0) }
            self = parts.count == 2 && parts[0] > 0 && parts[1] > 0 ? .mode(width: parts[0], height: parts[1], hidpi: hidpi) : .host
        default: self = .host
        }
    }

    private static func key(_ hostID: String) -> String { "client.resolution.\(hostID)" }

    public static func load(hostID: String, defaults: UserDefaults = .standard) -> ResolutionChoice {
        ResolutionChoice(stored: defaults.string(forKey: key(hostID)))
    }

    public func save(hostID: String, defaults: UserDefaults = .standard) {
        if self == .host { defaults.removeObject(forKey: Self.key(hostID)) } else { defaults.set(stored, forKey: Self.key(hostID)) }
    }

    /// The mode to ask for: nil means the host's own resolution. `fit` is the client's
    /// screen or window size in points, `scale` its pixels per point.
    public func wanted(from modes: [FHDisplayMode], fit: CGSize, scale: CGFloat = 2) -> FHDisplayMode? {
        switch self {
        case .host:
            return nil
        case .fit:
            return Self.bestFit(modes, for: fit, scale: scale)
        case let .mode(w, h, hidpi):
            return modes.first { Int($0.widthPt) == w && Int($0.heightPt) == h && $0.hidpi == hidpi }
                ?? modes.first { Int($0.widthPt) == w && Int($0.heightPt) == h }
        }
    }

    /// Below this width a Mac desktop gets cramped, however small the device is.
    public static let minFitWidth: CGFloat = 1024

    /// A screen at least this tall (short side, points) has room for a desktop drawn at
    /// its own pixels: an iPad, an open iPhone Duo (951×669 pt at 3x; closed, 678×466).
    /// Phones (at most ~440 pt) don't.
    public static let largeScreenShortSide: CGFloat = 520

    /// The Mac width (points) Fit aims for. A phone gets a desktop as wide as its screen
    /// in points (never under `minFitWidth`), so Mac text is about the size of its own.
    /// A large screen gets one whose HiDPI pixels match its own: an open iPhone Duo (3x)
    /// drew a desktop of its width in points with 2 pixels per point, enlarged 1.5 times,
    /// which blurred it (2026-12-09). An iPad (2x) gets the same as before.
    public static func fitTargetWidth(for size: CGSize, scale: CGFloat) -> CGFloat {
        let long = max(size.width, size.height), short = min(size.width, size.height)
        var target = max(long, minFitWidth)
        if short >= largeScreenShortSide, scale > 2 {
            target = max(target, long * min(scale, 3) / 2)
        }
        return target
    }

    /// A mode with fewer pixels across than this share of what Fit wants (or of the
    /// display's most, if it has fewer) isn't considered while sharper ones exist.
    public static let minFitSharpness: CGFloat = 0.7

    /// Pixels across the stream carries in `m`.
    static func pixelWidth(_ m: FHDisplayMode) -> CGFloat { CGFloat(m.widthPt) * (m.hidpi ? 2 : 1) }

    /// The mode closest to the device's shape, then closest to `fitTargetWidth`, HiDPI on
    /// a tie, among the modes sharp enough for it (`minFitSharpness`). Mac displays are
    /// landscape, so a portrait device is matched as if turned sideways (people turn the
    /// phone for the Mac screen). An open iPhone Duo (about 1.42:1) on a Mac that also
    /// lists 1024×768 at 1x got that low-resolution 4:3 mode: black bars on both sides and
    /// a soft picture (2026-12-10); a sharp 16:10 or 16:9 mode with thin bars is better.
    public static func bestFit(_ modes: [FHDisplayMode], for size: CGSize, scale: CGFloat = 2) -> FHDisplayMode? {
        guard size.width > 0, size.height > 0, !modes.isEmpty else { return nil }
        let long = max(size.width, size.height), short = min(size.width, size.height)
        let aspect = long / short
        let targetWidth = fitTargetWidth(for: size, scale: scale)
        let most = modes.map(pixelWidth).max() ?? 0
        let floor = min(targetWidth * 2, most) * minFitSharpness
        let sharp = modes.filter { pixelWidth($0) >= floor }
        let modes = sharp.isEmpty ? modes : sharp
        func shapeError(_ m: FHDisplayMode) -> CGFloat {
            guard m.heightPt > 0 else { return .infinity }
            return abs(log(CGFloat(m.widthPt) / CGFloat(m.heightPt) / aspect))
        }
        let bestShape = modes.map(shapeError).min() ?? .infinity
        let sameShape = modes.filter { shapeError($0) <= bestShape + 0.03 }
        return sameShape.min { a, b in
            let da = abs(CGFloat(a.widthPt) - targetWidth), db = abs(CGFloat(b.widthPt) - targetWidth)
            if da != db { return da < db }
            return a.hidpi && !b.hidpi
        }
    }
}
