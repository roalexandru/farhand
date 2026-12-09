import Foundation

/// This device's own name, as Macs and the server see it. The owner may set one
/// (`key`); otherwise it's the system's name, noted at launch. iOS gives apps only
/// "iPhone" or "iPad", so on iOS a set name is how Macs tell devices apart.
public enum DeviceName {
    public static let key = "client.deviceName"
    static let systemKey = "client.systemDeviceName"

    /// The name used when the owner hasn't set one. Call once at launch.
    public static func registerSystemName(_ name: String, defaults: UserDefaults = .standard) {
        defaults.set(PeerName.sanitize(name), forKey: systemKey)
    }

    /// The name the owner set, if any. Only this is sent to Macs, so a device that was
    /// never renamed keeps the name it paired with.
    public static func chosen(_ defaults: UserDefaults = .standard) -> String? {
        guard let s = defaults.string(forKey: key), !s.isEmpty else { return nil }
        return PeerName.sanitize(s)
    }

    /// The set name, else the system's (sanitized like a pairing name).
    public static func current(_ defaults: UserDefaults = .standard) -> String {
        chosen(defaults) ?? PeerName.sanitize(defaults.string(forKey: systemKey) ?? "")
    }

    /// Saves `name`; a blank one goes back to the system's.
    public static func set(_ name: String, defaults: UserDefaults = .standard) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(PeerName.sanitize(trimmed), forKey: key) }
    }
}
