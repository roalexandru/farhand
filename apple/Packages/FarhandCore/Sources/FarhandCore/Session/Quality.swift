import Foundation

/// Encoder shape for a quality preset (protocol README §7).
public struct QualityProfile: Equatable, Sendable {
    public var maxWidth: Int        // captured/encoded pixel width cap
    public var fps: Int
    public var maxBitrateBps: Int

    public init(maxWidth: Int, fps: Int, maxBitrateBps: Int) {
        self.maxWidth = maxWidth
        self.fps = fps
        self.maxBitrateBps = maxBitrateBps
    }

    /// Upper bound for a client-requested bitrate (50 Mbit/s, well above the High preset).
    public static let maxBitrateKbps: UInt32 = 50_000

    public static func resolve(_ q: FHVideoQuality, nativeWidth: Int, clientIsPhone: Bool) -> QualityProfile {
        var p: QualityProfile
        switch q.preset {
        case .high:
            p = QualityProfile(maxWidth: min(nativeWidth, 3840), fps: 60, maxBitrateBps: 20_000_000)
        case .balanced:
            p = QualityProfile(maxWidth: min(nativeWidth, 1920), fps: 60, maxBitrateBps: 8_000_000)
        case .low:
            p = QualityProfile(maxWidth: min(nativeWidth, 1280), fps: 30, maxBitrateBps: 2_500_000)
        case .auto, .UNRECOGNIZED:
            // Phones show ~1200 px across; Macs benefit from more pixels for text.
            p = clientIsPhone
                ? QualityProfile(maxWidth: min(nativeWidth, 1920), fps: 60, maxBitrateBps: 8_000_000)
                : QualityProfile(maxWidth: min(nativeWidth, 2560), fps: 60, maxBitrateBps: 14_000_000)
        }
        if q.maxFps > 0 { p.fps = Int(min(q.maxFps, 60)) }
        // Peer-supplied: bound it so a client can't make the host encode at an absurd rate (F-29).
        if q.maxBitrateKbps > 0 { p.maxBitrateBps = Int(min(q.maxBitrateKbps, Self.maxBitrateKbps)) * 1000 }
        return p
    }

    /// Output size preserving aspect ratio, even dimensions (H.264 needs them).
    public func outputSize(nativeWidth: Int, nativeHeight: Int) -> (width: Int, height: Int) {
        guard nativeWidth > 0, nativeHeight > 0 else { return (maxWidth, maxWidth * 9 / 16) }
        let scale = min(1.0, Double(maxWidth) / Double(nativeWidth))
        let w = Int((Double(nativeWidth) * scale).rounded()) & ~1
        let h = Int((Double(nativeHeight) * scale).rounded()) & ~1
        return (max(w, 2), max(h, 2))
    }
}
