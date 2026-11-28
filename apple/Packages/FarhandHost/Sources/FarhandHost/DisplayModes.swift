import CoreGraphics
import FarhandCore
import Foundation

/// "Allow devices to change the resolution" (Mac Settings, default on).
public enum ResolutionDefaults {
    public static let allowKey = "host.allowResolutionChange"
    public static var allowed: Bool { UserDefaults.standard.object(forKey: allowKey) as? Bool ?? true }
}

/// The resolutions a client may run the captured display at (README §6, SetResolution),
/// and the switch itself.
///
/// Every switch is made with `.forAppOnly`: macOS undoes it when Farhand quits or
/// crashes, so a session can never leave the owner's Mac at a client's resolution.
/// Farhand also puts it back itself when the session ends or switches displays.
enum DisplayModes {
    /// What one CGDisplayMode looks like, without CoreGraphics (unit-testable).
    struct Mode: Equatable {
        var widthPt: Int
        var heightPt: Int
        var pixelWidth: Int
        var pixelHeight: Int
        var refreshRate: Double
        var usableForDesktop: Bool

        var hidpi: Bool { pixelWidth >= widthPt * 2 && widthPt > 0 }

        var wire: FHDisplayMode {
            var m = FHDisplayMode()
            m.widthPt = UInt32(widthPt)
            m.heightPt = UInt32(heightPt)
            m.hidpi = hidpi
            return m
        }
    }

    /// Smallest point width offered: anything narrower makes most Mac apps unusable.
    static let minWidthPt = 800

    /// One mode per point size, largest first. Among modes of the same point size it keeps
    /// the HiDPI one (sharp text), then the refresh rate closest to the current mode's.
    static func choices(_ all: [Mode], currentRefresh: Double) -> [Mode] {
        var best: [String: Mode] = [:]
        for m in all where m.usableForDesktop && m.widthPt >= minWidthPt && m.heightPt > 0 {
            let key = "\(m.widthPt)x\(m.heightPt)"
            guard let have = best[key] else { best[key] = m; continue }
            if better(m, than: have, refresh: currentRefresh) { best[key] = m }
        }
        return best.values.sorted { a, b in
            a.widthPt != b.widthPt ? a.widthPt > b.widthPt : a.heightPt > b.heightPt
        }
    }

    private static func better(_ a: Mode, than b: Mode, refresh: Double) -> Bool {
        if a.hidpi != b.hidpi { return a.hidpi }
        let da = abs(a.refreshRate - refresh), db = abs(b.refreshRate - refresh)
        if da != db { return da < db }
        return a.pixelWidth > b.pixelWidth
    }

    /// The listed mode a client asked for; nil if it isn't one of `choices`.
    static func match(_ wanted: FHDisplayMode, in choices: [Mode]) -> Mode? {
        choices.first { $0.widthPt == Int(wanted.widthPt) && $0.heightPt == Int(wanted.heightPt) && $0.hidpi == wanted.hidpi }
    }

    // MARK: CoreGraphics

    private static func describe(_ m: CGDisplayMode) -> Mode {
        Mode(widthPt: m.width, heightPt: m.height, pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight,
             refreshRate: m.refreshRate, usableForDesktop: m.isUsableForDesktopGUI())
    }

    private static func all(_ display: CGDirectDisplayID) -> [CGDisplayMode] {
        // Without this option macOS leaves out the HiDPI ("looks like") variants.
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? []
    }

    /// The modes a client can pick for `display`, largest first.
    static func list(_ display: CGDirectDisplayID) -> [FHDisplayMode] {
        let current = CGDisplayCopyDisplayMode(display)?.refreshRate ?? 60
        return choices(all(display).map(describe), currentRefresh: current).map(\.wire)
    }

    /// Switches `display` to `wanted` until Farhand quits or `restore()` runs. False if
    /// the mode isn't offered or macOS refused it.
    static func apply(_ wanted: FHDisplayMode, to display: CGDirectDisplayID) -> Bool {
        let modes = all(display)
        let current = CGDisplayCopyDisplayMode(display)?.refreshRate ?? 60
        guard let pick = match(wanted, in: choices(modes.map(describe), currentRefresh: current)),
              let mode = modes.first(where: { describe($0) == pick }) else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, display, mode, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .forAppOnly) == .success
    }

    /// Puts every display back to the owner's own settings (undoes `.forAppOnly` changes).
    static func restore() {
        CGRestorePermanentDisplayConfiguration()
    }
}
