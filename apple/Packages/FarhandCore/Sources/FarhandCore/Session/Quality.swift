import Foundation

/// Encoder shape for a quality preset (protocol README §7).
public struct QualityProfile: Equatable, Sendable {
    public var maxWidth: Int        // captured/encoded pixel width cap
    public var fps: Int
    public var maxBitrateBps: Int
    /// Captured/encoded pixel count cap (both dimensions scale together).
    public var maxPixels: Int

    public init(maxWidth: Int, fps: Int, maxBitrateBps: Int, maxPixels: Int = QualityProfile.maxStreamPixels) {
        self.maxWidth = maxWidth
        self.fps = fps
        self.maxBitrateBps = maxBitrateBps
        self.maxPixels = maxPixels
    }

    /// Upper bound for a client-requested bitrate (50 Mbit/s, well above the High preset).
    public static let maxBitrateKbps: UInt32 = 50_000

    /// The largest frame every end can encode and decode in hardware: H.264 level 5.2
    /// (the level the SDP is raised to) and H.265 Main level 5.1 both stop at 4096 px wide
    /// and about 8.9 million pixels (4096x2176).
    public static let maxStreamWidth = 4096
    public static let maxStreamPixels = 4096 * 2176

    /// `nativeWidth` x `nativeHeight`: the captured display's pixels (height 0 if unknown).
    ///
    /// Auto and High send the display at its own pixels, up to the hardware limit. Auto on
    /// a phone used to stop at 1920 px: a 5120x1440 monitor reached the iPhone at 37.5%,
    /// and zoom (the most used feature in telemetry) only enlarged the blur (2026-12-08).
    /// Phones and Macs now get the same; `clientIsPhone` is kept for the callers.
    public static func resolve(_ q: FHVideoQuality, nativeWidth: Int, nativeHeight: Int = 0, clientIsPhone: Bool) -> QualityProfile {
        var p: QualityProfile
        let full = min(nativeWidth, maxStreamWidth)
        func scaled(perMegapixel: Double, floor: Int, ceiling: Int) -> Int {
            let out = QualityProfile(maxWidth: full, fps: 60, maxBitrateBps: 0).outputSize(nativeWidth: nativeWidth, nativeHeight: nativeHeight)
            let mpx = Double(out.width * out.height) / 1_000_000
            return min(ceiling, max(floor, Int(mpx * perMegapixel)))
        }
        switch q.preset {
        case .high:
            p = QualityProfile(maxWidth: full, fps: 60,
                               maxBitrateBps: scaled(perMegapixel: 6_000_000, floor: 20_000_000, ceiling: 40_000_000))
        case .balanced:
            p = QualityProfile(maxWidth: min(nativeWidth, 1920), fps: 60, maxBitrateBps: 8_000_000)
        case .low:
            p = QualityProfile(maxWidth: min(nativeWidth, 1280), fps: 30, maxBitrateBps: 2_500_000)
        case .auto, .UNRECOGNIZED:
            // About 4 Mbit/s per million pixels (1080p: 8 Mbit/s, 1440p: 14): enough for
            // moving pictures; a still screen is sharpened by StillRefinePolicy anyway.
            p = QualityProfile(maxWidth: full, fps: 60,
                               maxBitrateBps: scaled(perMegapixel: 4_000_000, floor: 8_000_000, ceiling: 24_000_000))
        }
        if q.maxFps > 0 { p.fps = Int(min(q.maxFps, 60)) }
        // Peer-supplied: bound it so a client can't make the host encode at an absurd rate (F-29).
        if q.maxBitrateKbps > 0 { p.maxBitrateBps = Int(min(q.maxBitrateKbps, Self.maxBitrateKbps)) * 1000 }
        return p
    }

    /// Output size preserving aspect ratio, within `maxWidth` and `maxPixels`, even
    /// dimensions (H.264 needs them).
    public func outputSize(nativeWidth: Int, nativeHeight: Int) -> (width: Int, height: Int) {
        guard nativeWidth > 0, nativeHeight > 0 else { return (maxWidth, maxWidth * 9 / 16) }
        let byWidth = Double(maxWidth) / Double(nativeWidth)
        let byPixels = (Double(maxPixels) / (Double(nativeWidth) * Double(nativeHeight))).squareRoot()
        let scale = min(1.0, byWidth, byPixels)
        let w = Int((Double(nativeWidth) * scale).rounded(.down)) & ~1
        let h = Int((Double(nativeHeight) * scale).rounded(.down)) & ~1
        return (max(w, 2), max(h, 2))
    }
}
