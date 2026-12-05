import Foundation
import UserNotifications

/// "<device> is controlling this Mac": a local notification when a session starts
/// (security review F-10), so a connection made while the owner was away is still in
/// Notification Center when they come back. Nothing leaves this Mac.
///
/// Permission is asked the first time it's needed (the first session, or when the
/// setting is switched on). If the owner says no, nothing is posted and nothing else
/// changes: the session history in Settings ▸ Devices doesn't depend on it.
enum SessionNotifier {
    private static let presenter = Presenter()

    /// Asks for permission if the owner hasn't answered yet.
    static func requestPermission() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func sessionStarted(deviceName: String, terminal: Bool) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = presenter
        let title = title(deviceName: deviceName, terminal: terminal)
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .denied: return
            case .notDetermined:
                center.requestAuthorization(options: [.alert]) { granted, _ in
                    if granted { post(title, to: center) }
                }
            default: post(title, to: center)
            }
        }
    }

    static func title(deviceName: String, terminal: Bool) -> String {
        terminal ? "\(deviceName) opened a terminal on this Mac" : "\(deviceName) is controlling this Mac"
    }

    private static func post(_ title: String, to center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "See Settings ▸ Devices for recent sessions."
        // One identifier per session start, so earlier ones stay in Notification Center.
        center.add(UNNotificationRequest(identifier: "session-\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// Only inside the app bundle (the notification center traps without one).
    private static var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    /// Farhand is a menu bar app and may count as frontmost: show the banner anyway.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .list])
        }
    }
}
