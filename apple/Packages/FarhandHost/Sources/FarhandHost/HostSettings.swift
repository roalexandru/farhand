import FarhandCore
import Foundation

/// The owner's switches for what a paired device may do on this Mac. They live in the
/// HMAC-protected trust store (`TrustStore` flags), like Pause and "Allow terminal
/// access", not in UserDefaults: any process running as the user can write a default
/// (`defaults write ai.pmnotes.farhand.mac …`), which flipped the gate while Settings
/// still showed it off (security review F-01, S7). A flag is set when the feature is
/// *off*, so a store with no flags (a new install) has everything on, as before.
public enum HostSetting: String, CaseIterable, Sendable {
    /// "Allow file transfer"
    case fileTransfer
    /// "Share clipboard with devices"
    case clipboard
    /// "Allow devices to change the resolution"
    case resolutionChange
    /// "Use router port mapping"
    case routerMapping
    /// "Notify when a device connects" (F-10). Not a gate, but kept here for the same
    /// reason: a `defaults write` must not be able to silence the notification.
    case sessionNotifications

    /// The trust-store flag: true when the owner turned the feature off.
    public var flag: String {
        switch self {
        case .fileTransfer: "host.fileTransferDisabled"
        case .clipboard: "host.clipboardDisabled"
        case .resolutionChange: "host.resolutionChangeDisabled"
        case .routerMapping: "host.routerMappingDisabled"
        case .sessionNotifications: "host.sessionNotificationsDisabled"
        }
    }

    /// Where builds up to 0.1.10 kept it (UserDefaults, true = on, absent = on).
    public var legacyDefaultsKey: String {
        switch self {
        case .fileTransfer: "host.allowFileTransfer"
        case .clipboard: "host.shareClipboard"
        case .resolutionChange: "host.allowResolutionChange"
        case .routerMapping: "host.allowRouterMapping"
        // Never a default in any build, and never read (see `readsDefault`).
        case .sessionNotifications: "host.notifyOnConnect"
        }
    }

    /// Set once the old defaults have been taken over.
    public static let migratedFlag = "host.settingsMigrated"

    /// Whether the feature is on. The old default is still read in two cases, and only
    /// ever to turn a feature *off* (nothing a default says can turn one on):
    /// until `migrate` has run (so an owner's "off" holds from the first moment), and in
    /// Debug builds, where the end-to-end suite switches file transfer off that way.
    public func isOn(_ trust: TrustStore, defaults: UserDefaults = .standard) -> Bool {
        if trust.flag(flag) { return false }
        if readsDefault, Self.readsLegacyDefaults(trust), defaults.object(forKey: legacyDefaultsKey) as? Bool == false { return false }
        return true
    }

    /// A default may only ever make this Mac *more* closed. For the four gates "off" is
    /// that; for the notification "off" is the weaker state, so no default is read for it.
    var readsDefault: Bool { self != .sessionNotifications }

    static func readsLegacyDefaults(_ trust: TrustStore) -> Bool {
        #if DEBUG
        true
        #else
        !trust.flag(migratedFlag)
        #endif
    }

    /// Saves the owner's choice; false if it couldn't be saved (it still holds until
    /// Farhand quits, see `TrustStore.setFlag`).
    @discardableResult
    public func set(_ on: Bool, in trust: TrustStore, defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
        // The switch in Settings wins over a default left by a test run.
        defaults.removeObject(forKey: legacyDefaultsKey)
        #endif
        return trust.setFlag(flag, !on)
    }

    /// Takes the choices of an install that kept them in UserDefaults into the trust
    /// store, once: every feature the owner had turned off stays off. Nothing is turned
    /// on (on is the default), so a default written by another process can't use the
    /// migration to open anything. The old defaults are removed only when everything was
    /// saved; otherwise it runs again at the next launch. Returns true once migrated.
    @discardableResult
    public static func migrate(from defaults: UserDefaults = .standard, into trust: TrustStore) -> Bool {
        if trust.flag(migratedFlag) { return true }
        var saved = true
        for s in allCases where s.readsDefault && defaults.object(forKey: s.legacyDefaultsKey) as? Bool == false {
            saved = trust.setFlag(s.flag, true) && saved
        }
        guard saved, trust.setFlag(migratedFlag, true) else { return false }
        for s in allCases { defaults.removeObject(forKey: s.legacyDefaultsKey) }
        return true
    }
}
