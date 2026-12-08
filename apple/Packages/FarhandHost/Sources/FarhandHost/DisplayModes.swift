import ColorSync
import CoreGraphics
import FarhandCore
import Foundation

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

    /// The mode `display` runs at now.
    static func current(_ display: CGDirectDisplayID) -> Mode? {
        CGDisplayCopyDisplayMode(display).map(describe)
    }

    /// Sets `display` to exactly `wanted` (any refresh rate if that one is gone), app-only.
    static func applyExact(_ wanted: Mode, to display: CGDirectDisplayID) -> Bool {
        let modes = all(display)
        guard let mode = modes.first(where: { describe($0) == wanted })
                ?? modes.first(where: { describe($0).sameSize(as: wanted) }) else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, display, mode, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .forAppOnly) == .success
    }

    /// A display's UUID: unlike its CGDirectDisplayID it survives the display dropping
    /// off and coming back, which some large monitors do when they change mode.
    static func uuid(_ display: CGDirectDisplayID) -> String? {
        guard let u = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, u) as String?
    }

    /// The online display with `uuid`, if any.
    static func display(uuid: String) -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { Self.uuid($0) == uuid }
    }
}

extension DisplayModes.Mode {
    /// Same points and pixels (the refresh rate may differ).
    func sameSize(as o: DisplayModes.Mode) -> Bool {
        widthPt == o.widthPt && heightPt == o.heightPt && pixelWidth == o.pixelWidth && pixelHeight == o.pixelHeight
    }
}

/// Remembers the owner's own mode before a client's first switch and puts it back,
/// checking that it really came back.
///
/// `CGRestorePermanentDisplayConfiguration` alone was trusted before: a user's 32:9
/// monitor stayed at the client's 1024x768 while the client showed "The Mac's Own"
/// (2026-12-08). Now the restore is checked against the remembered mode, which is set
/// explicitly if macOS didn't put it back, and the display is found by UUID, since a
/// monitor that drops off while switching modes may come back with a new ID.
final class ResolutionKeeper: @unchecked Sendable {
    struct Env {
        var uuid: (CGDirectDisplayID) -> String?
        var display: (String) -> CGDirectDisplayID?
        var current: (CGDirectDisplayID) -> DisplayModes.Mode?
        var applyExact: (DisplayModes.Mode, CGDirectDisplayID) -> Bool
        var restorePermanent: () -> Void

        static let system = Env(uuid: DisplayModes.uuid, display: DisplayModes.display(uuid:),
                                current: DisplayModes.current, applyExact: DisplayModes.applyExact,
                                restorePermanent: DisplayModes.restore)
    }

    struct Changed: Equatable {
        var displayID: CGDirectDisplayID
        var uuid: String?
        var original: DisplayModes.Mode
    }

    /// `.pending`: a changed display is offline right now (monitors often drop out while
    /// switching modes); its record stays, so a later restore finishes the job.
    enum RestoreResult: Equatable { case nothing, restored, failed, pending }

    private let env: Env
    private let lock = NSLock()
    /// One record per display a client switched (a client can switch several in turn).
    private var changed_: [Changed] = []

    init(env: Env = .system) { self.env = env }

    var changed: [Changed] { lock.withLock { changed_ } }
    var hasChanges: Bool { lock.withLock { !changed_.isEmpty } }

    /// Call before switching `display`: notes its mode the first time only, so a second
    /// switch still goes back to the owner's mode, not to the first switch's. Returns
    /// whether it took a new note (so a refused switch can `forget` it).
    @discardableResult
    func willChange(_ display: CGDirectDisplayID) -> Bool {
        let uuid = env.uuid(display)
        guard !isChanged(display, uuid: uuid), let mode = env.current(display) else { return false }
        return lock.withLock {
            guard !changed_.contains(where: { matches($0, display, uuid) }) else { return false }
            changed_.append(Changed(displayID: display, uuid: uuid, original: mode))
            return true
        }
    }

    /// Drops `display`'s note (the switch it was taken for didn't happen).
    func forget(_ display: CGDirectDisplayID) {
        let uuid = env.uuid(display)
        lock.withLock { changed_.removeAll { matches($0, display, uuid) } }
    }

    /// Whether `display` (by ID or UUID) runs at a mode a client chose.
    func isChanged(_ display: CGDirectDisplayID) -> Bool { isChanged(display, uuid: env.uuid(display)) }

    private func isChanged(_ display: CGDirectDisplayID, uuid: String?) -> Bool {
        lock.withLock { changed_.contains { matches($0, display, uuid) } }
    }

    /// The changed display's current ID (it may have a new one), or nil if it's offline.
    func liveID(of c: Changed) -> CGDirectDisplayID? {
        if let u = c.uuid { return env.display(u) }
        return env.current(c.displayID) != nil ? c.displayID : nil
    }

    /// Puts the owners' modes back. A display still at the client's mode (`.failed`) or
    /// offline (`.pending`) keeps its record, so the client still sees the resolution as
    /// changed and a later restore tries again.
    @discardableResult
    func restore() -> RestoreResult {
        let records = changed
        guard !records.isEmpty else { return .nothing }
        env.restorePermanent()
        var failed = false, pending = false
        for c in records {
            guard let id = liveID(of: c) else { pending = true; continue }
            if env.current(id)?.sameSize(as: c.original) == true
                || (env.applyExact(c.original, id) && env.current(id)?.sameSize(as: c.original) == true) {
                clear(c)
            } else {
                failed = true
            }
        }
        return failed ? .failed : pending ? .pending : .restored
    }

    private func clear(_ c: Changed) { lock.withLock { changed_.removeAll { $0 == c } } }

    private func matches(_ c: Changed, _ id: CGDirectDisplayID, _ uuid: String?) -> Bool {
        if let a = c.uuid, let b = uuid { return a == b }
        return c.displayID == id
    }
}
