import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Farhand design tokens: teal accent; amber only while a Mac is being controlled.
///
/// The neutral tokens follow the system appearance. On iOS `background` and `surface` are
/// the system grouped-background colours; the remote screen and the terminal draw on the
/// fixed `stage` / `stageSurface` instead (and force `.dark`). `ink`, `accentFill`,
/// `controlled` are fixed in both appearances.
///
/// Fonts scale with Dynamic Type on iOS (relative to the nearest text style) and are the
/// given point size at the default text size; on macOS they are fixed.
public enum Theme {
    #if canImport(UIKit)
    /// Window background: systemGroupedBackground.
    public static let background = Color(uiColor: .systemGroupedBackground)
    /// Cards and panels on `background`: secondarySystemGroupedBackground.
    public static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    #else
    /// Window background. Light: grouped-background grey; dark: near black.
    public static let background = Color(light: 0xF2F2F7, dark: 0x0B0D10)
    /// Cards and panels on `background`. Light: white; dark: charcoal.
    public static let surface = Color(light: 0xFFFFFF, dark: 0x16191E)
    #endif
    /// Behind a remote screen or a terminal (always dark): the terminal's own background.
    public static let stage = Color(hex: TerminalPalette.background)
    /// Cards drawn over `stage` (session ended, shell exited).
    public static let stageSurface = Color(hex: 0x16191E)
    /// Keys, chips and pills drawn on a surface.
    public static let surfaceRaised = Color(light: 0xE9ECF0, dark: 0x1E2228)
    public static let stroke = Color(light: 0x000000, lightOpacity: 0.08, dark: 0xFFFFFF, darkOpacity: 0.08)
    /// Text, icons and tints. Darker teal in light so it reads on white (5:1).
    public static let accent = Color(light: 0x0B7C72, dark: 0x2DD4BF)
    /// Tint for system prominent buttons (white label): deep teal, a little lighter in dark
    /// so it still reads on black. White on it is at least 4.5:1 in both appearances.
    public static let accentButton = Color(light: 0x0B7C72, dark: 0x0C8076)
    /// Filled accent shapes with `ink` on top (AccentButtonStyle): bright teal in both appearances.
    public static let accentFill = Color(hex: 0x2DD4BF)
    /// Fixed near-black for labels on `accentFill`, `controlled` or `danger` fills, in both appearances.
    public static let ink = Color(hex: 0x0B0D10)
    public static let controlled = Color(hex: 0xF5A524)
    /// Errors and End. Slightly deeper in light so red text stays legible on white.
    public static let danger = Color(light: 0xD93F3C, dark: 0xF0605D)
    public static let textPrimary = Color(light: 0x000000, lightOpacity: 0.88, dark: 0xFFFFFF, darkOpacity: 0.94)
    public static let textSecondary = Color(light: 0x3C3C43, lightOpacity: 0.72, dark: 0xFFFFFF, darkOpacity: 0.62)
    public static let textTertiary = Color(light: 0x3C3C43, lightOpacity: 0.5, dark: 0xFFFFFF, darkOpacity: 0.4)

    public static let corner: CGFloat = 14

    public static func title(_ size: CGFloat = 22) -> Font { font(size, weight: .semibold) }
    public static func body(_ size: CGFloat = 15) -> Font { font(size) }
    public static func mono(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
        font(size, weight: weight, design: .monospaced)
    }

    /// `size` points at the default text size. On iOS it scales with Dynamic Type like the
    /// nearest text style (iOS 26+: exactly in proportion; earlier: that style's size).
    public static func font(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        #if os(iOS)
        let (style, base) = textStyle(near: size)
        let f = Font.system(style, design: design, weight: weight)
        if #available(iOS 26.0, *), size != base { return f.scaled(by: size / base) }
        return f
        #else
        return .system(size: size, weight: weight, design: design)
        #endif
    }

    #if os(iOS)
    /// The iOS text style closest to `size`, with its size at the default (Large) setting.
    static func textStyle(near size: CGFloat) -> (Font.TextStyle, CGFloat) {
        let styles: [(Font.TextStyle, CGFloat)] = [
            (.caption2, 11), (.caption, 12), (.footnote, 13), (.subheadline, 15), (.callout, 16),
            (.body, 17), (.title3, 20), (.title2, 22), (.title, 28), (.largeTitle, 34),
        ]
        return styles.min { abs($0.1 - size) < abs($1.1 - size) }!
    }
    #endif
}

public extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }

    /// A colour that follows the appearance it is drawn in (the system's, or a
    /// `.colorScheme` / `.preferredColorScheme` override).
    init(light: UInt32, lightOpacity: Double = 1, dark: UInt32, darkOpacity: Double = 1) {
        #if canImport(UIKit)
        let l = UIColor(hex: light, alpha: lightOpacity), d = UIColor(hex: dark, alpha: darkOpacity)
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? d : l })
        #elseif canImport(AppKit)
        let l = NSColor(hex: light, alpha: lightOpacity), d = NSColor(hex: dark, alpha: darkOpacity)
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l })
        #endif
    }
}

#if canImport(UIKit)
private extension UIColor {
    convenience init(hex: UInt32, alpha: Double) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
#elseif canImport(AppKit)
private extension NSColor {
    convenience init(hex: UInt32, alpha: Double) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
#endif

public struct SurfaceStyle: ViewModifier {
    var fill: Color = Theme.surface
    public func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.stroke))
    }
}

public extension View {
    /// A card: `Theme.surface` (or `fill`, e.g. `Theme.stageSurface` over a remote screen).
    func farhandSurface(_ fill: Color = Theme.surface) -> some View { modifier(SurfaceStyle(fill: fill)) }
}

public struct AccentButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.font(15, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Theme.accentFill.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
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
