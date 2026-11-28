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
    /// screen or window size in points.
    public func wanted(from modes: [FHDisplayMode], fit: CGSize) -> FHDisplayMode? {
        switch self {
        case .host:
            return nil
        case .fit:
            return Self.bestFit(modes, for: fit)
        case let .mode(w, h, hidpi):
            return modes.first { Int($0.widthPt) == w && Int($0.heightPt) == h && $0.hidpi == hidpi }
                ?? modes.first { Int($0.widthPt) == w && Int($0.heightPt) == h }
        }
    }

    /// Below this width a Mac desktop gets cramped, however small the device is.
    public static let minFitWidth: CGFloat = 1024

    /// The mode closest to the device's shape, then closest to its size (never narrower
    /// than `minFitWidth`), HiDPI on a tie. Mac displays are landscape, so a portrait
    /// device is matched as if turned sideways (people turn the phone for the Mac screen).
    public static func bestFit(_ modes: [FHDisplayMode], for size: CGSize) -> FHDisplayMode? {
        guard size.width > 0, size.height > 0, !modes.isEmpty else { return nil }
        let long = max(size.width, size.height), short = min(size.width, size.height)
        let aspect = long / short
        let targetWidth = max(long, minFitWidth)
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

    /// "1280 × 800" for a menu.
    public static func label(_ m: FHDisplayMode) -> String {
        "\(m.widthPt) × \(m.heightPt)\(m.hidpi ? "" : " (low resolution)")"
    }
}
