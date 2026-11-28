import SwiftUI

/// Farhand design tokens: dark-first; teal accent; amber only while a Mac is being controlled.
public enum Theme {
    public static let background = Color(hex: 0x0B0D10)
    public static let surface = Color(hex: 0x16191E)
    public static let surfaceRaised = Color(hex: 0x1E2228)
    public static let stroke = Color.white.opacity(0.08)
    public static let accent = Color(hex: 0x2DD4BF)
    public static let controlled = Color(hex: 0xF5A524)
    public static let danger = Color(hex: 0xF0605D)
    public static let textPrimary = Color.white.opacity(0.94)
    public static let textSecondary = Color.white.opacity(0.62)
    public static let textTertiary = Color.white.opacity(0.4)

    public static let corner: CGFloat = 14

    public static func title(_ size: CGFloat = 22) -> Font { .system(size: size, weight: .semibold) }
    public static func body(_ size: CGFloat = 15) -> Font { .system(size: size) }
    public static func mono(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

public extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

public struct SurfaceStyle: ViewModifier {
    public func body(content: Content) -> some View {
        content
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.stroke))
    }
}

public extension View {
    func farhandSurface() -> some View { modifier(SurfaceStyle()) }
}

public struct AccentButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
    }
}

/// Terminal colours shared by the iPhone and Mac terminals (0xRRGGBB).
public enum TerminalPalette {
    public static let background: UInt32 = 0x0B0D10
    public static let foreground: UInt32 = 0xE3E7EC
    public static let accent: UInt32 = 0x2DD4BF
    /// Black, red, green, yellow, blue, magenta, cyan, white; then the bright variants.
    public static let ansi: [UInt32] = [
        0x1E2228, 0xF0605D, 0x5ED39A, 0xF5A524, 0x5B9DF5, 0xC08BF7, 0x2DD4BF, 0xC6CCD4,
        0x5C6573, 0xFF8481, 0x8BE8B6, 0xFFC45E, 0x8CBBFF, 0xD7B1FF, 0x76EADB, 0xF4F6F8,
    ]
}
