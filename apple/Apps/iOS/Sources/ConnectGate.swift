import FarhandClient
import FarhandCore
import LocalAuthentication
import SwiftUI
import UIKit

/// The app delegate exists for one decision: no third-party keyboards anywhere in
/// Farhand (security review F-32). The app types Mac passwords and every remote
/// keystroke; a keyboard extension with Full Access could read and send them on.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication.ExtensionPointIdentifier) -> Bool {
        extensionPointIdentifier != .keyboard
    }
}

/// "Require Face ID to Connect" (Settings, default off; security review F-31): with it
/// on, starting a screen or terminal session from the home screen asks for Face ID,
/// Touch ID or the passcode first, so an unlocked iPhone in someone else's hand doesn't
/// open the Macs it is paired with. Turning the setting off asks too.
///
/// It guards this app's home screen, nothing more: the Mac doesn't know about it.
enum ConnectGate {
    static let preferenceKey = "requireAuthToConnect"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: preferenceKey) }

    /// For one Mac: its own choice (Edit…), else the global setting. Changing either asks first.
    static func isOn(for hostID: String) -> Bool {
        MacPreferences.resolved(.requireAuth, hostID: hostID, global: isOn)
    }

    /// What this device can check: "Face ID", "Touch ID", "Optic ID" or "Passcode";
    /// nil when it has no passcode at all (nothing to ask for).
    static var method: String? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return nil }
        return methodName(context.biometryType)
    }

    static func methodName(_ type: LABiometryType) -> String {
        switch type {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        default: "Passcode"
        }
    }

    static func title(method: String?) -> String { "Require \(method ?? "Passcode") to Connect" }

    /// True when the session may start: the setting is off, or the owner just proved
    /// it's them. A device whose passcode was removed after the setting was turned on has
    /// nothing to check against and passes (iOS itself is then open to anyone holding it).
    static func mayConnect(to name: String, hostID: String) async -> Bool {
        guard isOn(for: hostID), !skippedForTests else { return true }
        return await authenticate(reason: "Connect to \(name)")
    }

    /// Asks for Face ID / Touch ID, falling back to the passcode. False if cancelled or failed.
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return (error as? LAError)?.code == .passcodeNotSet
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    /// Debug builds: the demo and UI-test launch paths never stop at a Face ID sheet
    /// (the Simulator has nobody to answer it).
    private static var skippedForTests: Bool {
        #if DEBUG
        let p = ProcessInfo.processInfo
        return p.environment["FARHAND_DEBUG_INVITE"] != nil
            || p.arguments.contains { $0 == "-FarhandDemoUnlock" || $0 == "-FarhandDemoSession" || $0 == "-FarhandTerminalDemo" || $0 == "-FarhandOpenSettings" }
        #else
        return false
        #endif
    }
}
