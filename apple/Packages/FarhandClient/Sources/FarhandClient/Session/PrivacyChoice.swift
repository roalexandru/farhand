import FarhandCore
import Foundation

/// The privacy screen this client wants on a host (README §6, Privacy screen): kept per
/// host, off by default, and asked for again at the start of every session with it.
public enum PrivacyChoice {
    private static func key(_ hostID: String) -> String { "client.privacyScreen.\(hostID)" }

    public static func load(hostID: String, defaults: UserDefaults = .standard) -> FHPrivacyScreen {
        switch defaults.string(forKey: key(hostID)) {
        case "frosted": .frosted
        case "opaque": .opaque
        default: .off
        }
    }

    public static func save(_ mode: FHPrivacyScreen, hostID: String, defaults: UserDefaults = .standard) {
        switch mode {
        case .frosted: defaults.set("frosted", forKey: key(hostID))
        case .opaque: defaults.set("opaque", forKey: key(hostID))
        default: defaults.removeObject(forKey: key(hostID))
        }
    }

    /// Forgets the choice (the host was forgotten).
    public static func forget(hostID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(hostID))
    }

    /// Menu titles.
    public static func title(_ mode: FHPrivacyScreen) -> String {
        switch mode {
        case .frosted: "Frosted Glass"
        case .opaque: "Dark Curtain"
        default: "Off"
        }
    }

    public static let menuModes: [FHPrivacyScreen] = [.off, .frosted, .opaque]
}
