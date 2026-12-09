import FarhandCore
import Foundation

/// What this device remembers about one paired Mac besides the pairing itself: a name of
/// its own and the stream quality. Like `ResolutionChoice` and `PrivacyChoice`, kept per
/// host ID on this device only, and dropped when the Mac is forgotten.
public enum MacPreferences {
    /// Longest name kept.
    public static let maxNameLength = 60

    private static func nameKey(_ hostID: String) -> String { "client.name.\(hostID)" }
    private static func qualityKey(_ hostID: String) -> String { "client.quality.\(hostID)" }

    /// The name chosen on this device, or nil to use the Mac's own.
    public static func name(hostID: String, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: nameKey(hostID)).flatMap(cleaned)
    }

    /// Saves `name`; empty, or the Mac's own name, goes back to the Mac's own.
    public static func setName(_ name: String?, macName: String, hostID: String, defaults: UserDefaults = .standard) {
        if let n = name.flatMap(cleaned), n != macName {
            defaults.set(n, forKey: nameKey(hostID))
        } else {
            defaults.removeObject(forKey: nameKey(hostID))
        }
    }

    /// Trimmed, control characters and line breaks removed, at most `maxNameLength`.
    public static func cleaned(_ s: String) -> String? {
        let flat = String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }))
        let t = String(flat.trimmingCharacters(in: .whitespaces).prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// Stream quality to start sessions with; Auto unless chosen.
    public static func quality(hostID: String, defaults: UserDefaults = .standard) -> FHQualityPreset {
        switch defaults.string(forKey: qualityKey(hostID)) {
        case "high": .high
        case "balanced": .balanced
        case "low": .low
        default: .auto
        }
    }

    public static func setQuality(_ q: FHQualityPreset, hostID: String, defaults: UserDefaults = .standard) {
        switch q {
        case .high: defaults.set("high", forKey: qualityKey(hostID))
        case .balanced: defaults.set("balanced", forKey: qualityKey(hostID))
        case .low: defaults.set("low", forKey: qualityKey(hostID))
        default: defaults.removeObject(forKey: qualityKey(hostID))
        }
    }

    /// Menu titles, in menu order.
    public static let qualities: [FHQualityPreset] = [.auto, .high, .balanced, .low]
    public static func title(_ q: FHQualityPreset) -> String {
        switch q {
        case .high: "High"
        case .balanced: "Balanced"
        case .low: "Low"
        default: "Auto"
        }
    }

    // MARK: client options that follow the global setting unless set for this Mac

    /// A global client setting this Mac may set differently.
    public enum Option: String, CaseIterable, Sendable {
        case shareClipboard, swapCtrlCmd, forceRelay, requireAuth
    }

    private static func optionKey(_ o: Option, _ hostID: String) -> String { "client.\(o.rawValue).\(hostID)" }

    /// This Mac's own value, or nil to follow the global setting.
    public static func option(_ o: Option, hostID: String, defaults: UserDefaults = .standard) -> Bool? {
        defaults.object(forKey: optionKey(o, hostID)) as? Bool
    }

    public static func setOption(_ o: Option, _ value: Bool?, hostID: String, defaults: UserDefaults = .standard) {
        if let value { defaults.set(value, forKey: optionKey(o, hostID)) } else { defaults.removeObject(forKey: optionKey(o, hostID)) }
    }

    /// The value in effect for this Mac.
    public static func resolved(_ o: Option, hostID: String, global: Bool, defaults: UserDefaults = .standard) -> Bool {
        option(o, hostID: hostID, defaults: defaults) ?? global
    }

    // MARK: what tapping the card does, and unexpected disconnects

    private static func tapKey(_ hostID: String) -> String { "client.tapOpensTerminal.\(hostID)" }
    private static func disconnectKey(_ hostID: String) -> String { "client.onDisconnect.\(hostID)" }

    /// Tapping this Mac's card opens a terminal instead of the screen.
    public static func tapOpensTerminal(hostID: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: tapKey(hostID))
    }

    public static func setTapOpensTerminal(_ on: Bool, hostID: String, defaults: UserDefaults = .standard) {
        if on { defaults.set(true, forKey: tapKey(hostID)) } else { defaults.removeObject(forKey: tapKey(hostID)) }
    }

    public static func onDisconnect(hostID: String, defaults: UserDefaults = .standard) -> DisconnectBehavior {
        defaults.string(forKey: disconnectKey(hostID)).flatMap(DisconnectBehavior.init(rawValue:)) ?? .ask
    }

    public static func setOnDisconnect(_ b: DisconnectBehavior, hostID: String, defaults: UserDefaults = .standard) {
        if b == .ask { defaults.removeObject(forKey: disconnectKey(hostID)) } else { defaults.set(b.rawValue, forKey: disconnectKey(hostID)) }
    }

    // MARK: After a session

    private static func afterKey(_ hostID: String) -> String { "client.afterSession.\(hostID)" }
    private static func hostAfterKey(_ hostID: String) -> String { "client.hostAfterSession.\(hostID)" }
    /// The Mac client's one choice for every Mac (Settings ▸ Controlling).
    public static let globalAfterSessionKey = "client.afterSession"

    /// What the Mac does with its screen when a session from this device ends: this Mac's
    /// choice, else this device's general one, else put it back as it was.
    public static func afterSession(hostID: String, defaults: UserDefaults = .standard) -> FHAfterSession {
        let raw = defaults.object(forKey: afterKey(hostID)) as? Int ?? defaults.object(forKey: globalAfterSessionKey) as? Int ?? 0
        return FHAfterSession(rawValue: raw) ?? .restore
    }

    public static func setAfterSession(_ c: FHAfterSession, hostID: String, defaults: UserDefaults = .standard) {
        defaults.set(c.rawValue, forKey: afterKey(hostID))
    }

    /// The choices, in the order they're offered.
    public static let afterSessionChoices: [FHAfterSession] = [.restore, .lock, .lockDisplayOff, .leave]

    public static func title(_ c: FHAfterSession) -> String {
        switch c {
        case .lock: "Lock the Mac"
        case .lockDisplayOff: "Lock and Turn Display Off"
        case .leave: "Leave It as It Is"
        default: "Put It Back as It Was"
        }
    }

    /// What the Mac said about after-session choices in its last screen session.
    public enum HostSupport: String, Sendable {
        /// Never connected since this build, or only terminal sessions.
        case unknown
        /// An older Farhand: it puts itself back as it was by its own setting.
        case unsupported
        case allowsLeave
        /// Its owner doesn't let devices leave it unlocked: "Leave" puts it back instead.
        case noLeave
    }

    public static func hostSupport(hostID: String, defaults: UserDefaults = .standard) -> HostSupport {
        defaults.string(forKey: hostAfterKey(hostID)).flatMap(HostSupport.init) ?? .unknown
    }

    /// Notes what a screen session's HostFeatures say. A host that sends features without
    /// `after_session` but with `unlock` (every screen session since 0.1.11) is older.
    public static func noteHostFeatures(_ f: FHHostFeatures, hostID: String, defaults: UserDefaults = .standard) {
        let s: HostSupport
        if f.afterSession { s = f.afterSessionLeave ? .allowsLeave : .noLeave } else if f.unlock { s = .unsupported } else { return }
        defaults.set(s.rawValue, forKey: hostAfterKey(hostID))
    }

    /// Everything kept for `hostID` on this device, for Forget.
    public static func forget(hostID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: nameKey(hostID))
        defaults.removeObject(forKey: qualityKey(hostID))
        for o in Option.allCases { defaults.removeObject(forKey: optionKey(o, hostID)) }
        defaults.removeObject(forKey: tapKey(hostID))
        defaults.removeObject(forKey: disconnectKey(hostID))
        defaults.removeObject(forKey: afterKey(hostID))
        defaults.removeObject(forKey: hostAfterKey(hostID))
        defaults.removeObject(forKey: "client.resolution.\(hostID)")
        PrivacyChoice.forget(hostID: hostID, defaults: defaults)
    }
}

/// What a screen session does when the connection is lost or fails (not when someone
/// ended it on purpose: on either device, the Mac's hotkey, a revoke, a pause, another
/// session taking over).
public enum DisconnectBehavior: String, CaseIterable, Sendable {
    /// Shows why, with Reconnect and Close (default).
    case ask
    /// Tries again a few times by itself (`ReconnectPolicy`), then shows why.
    case reconnect
    /// Goes back to the home screen.
    case close

    public var title: String {
        switch self {
        case .ask: "Show Reconnect"
        case .reconnect: "Reconnect Automatically"
        case .close: "Go Back to Your Macs"
        }
    }
}

/// When to try again after an unexpected disconnect (`DisconnectBehavior.reconnect`).
public enum ReconnectPolicy {
    /// Waits before each attempt; after the last, the session stays ended.
    public static let delays: [Duration] = [.seconds(1), .seconds(3), .seconds(8)]

    /// Whether this end is unexpected: errors and failures, never a deliberate end.
    public static func isUnexpected(_ reason: FHEndReason?) -> Bool {
        guard let reason else { return true }    // failed before going live
        return reason == .error
    }

    /// The wait before attempt `attempt` (0-based), or nil when out of attempts.
    public static func delay(attempt: Int) -> Duration? {
        attempt >= 0 && attempt < delays.count ? delays[attempt] : nil
    }
}
