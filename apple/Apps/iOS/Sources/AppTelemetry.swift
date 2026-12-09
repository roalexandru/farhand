import FarhandClient
import FarhandCore
import SwiftUI
import UIKit

/// Wires the shared TelemetryClient (FarhandCore) into the iOS app: app_launch,
/// MetricKit, background flush and the "Share usage data" switch.
@MainActor
enum AppTelemetry {
    static let privacyURL = URL(string: "https://farhand.pmnotes.ai/privacy")!
    private static var diagnostics: TelemetryDiagnosticsSubscriber?

    static func start(api: APIClient, existingInstall: Bool) {
        // Debug builds register as "dev" (AppVersion), so the Worker files what they send
        // under the dev channel, apart from users' numbers.
        let platform: TelemetryPlatform = UIDevice.current.userInterfaceIdiom == .pad ? .ipados : .ios
        let client = TelemetryClient(app: .current(platform: platform), transport: api)
        Telemetry.configure(client)
        let launch = TelemetryInstall.registerLaunch(existingInstall: existingInstall)
        Telemetry.record(.appLaunch(firstLaunch: launch.isFirst))
        Task.detached(priority: .utility) { await client.start() }
        diagnostics = TelemetryDiagnosticsSubscriber()
        _ = NetworkTypeMonitor.shared.current   // start watching now, so the first session knows its network
    }

    /// Going to the background: send the queue inside a short background-task window.
    static func flushInBackground() {
        guard Telemetry.client != nil else { return }
        let box = BackgroundTask()
        box.id = UIApplication.shared.beginBackgroundTask(withName: "telemetry") { box.end() }
        Task { @MainActor in
            await Telemetry.flush(timeout: 10)
            box.end()
        }
    }

    @MainActor
    private final class BackgroundTask {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
}

/// One-line first-run notice with the privacy link (home screen, before any Mac is paired).
struct UsageDataNotice: View {
    var body: some View {
        VStack(spacing: 4) {
            Text("Farhand shares anonymous usage and diagnostics data to improve quality. Change this in Settings.")
            Link("Privacy", destination: AppTelemetry.privacyURL)
                .foregroundStyle(Theme.accent)
        }
        .font(Theme.body(12))
        .foregroundStyle(Theme.textSecondary)
        .multilineTextAlignment(.center)
    }
}
