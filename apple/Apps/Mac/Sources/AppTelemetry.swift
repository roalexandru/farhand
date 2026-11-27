import FarhandCore
import Foundation
import SwiftUI

/// Wires the shared TelemetryClient (FarhandCore) into the Mac app: app_launch,
/// the onboarding funnel, MetricKit and the "Share usage data" switch.
@MainActor
enum AppTelemetry {
    static let privacyURL = URL(string: "https://farhand.pmnotes.ai/privacy")!
    private static var diagnostics: TelemetryDiagnosticsSubscriber?
    /// Set before the Screen Recording relaunch; the next launch reports relaunch_done.
    static let relaunchPendingKey = "telemetry.relaunchPending"

    static func start(api: APIClient, existingInstall: Bool) {
        let client = TelemetryClient(app: .current(platform: .mac), transport: api)
        Telemetry.configure(client)
        let launch = TelemetryInstall.registerLaunch(existingInstall: existingInstall)
        Telemetry.record(.appLaunch(firstLaunch: launch.isFirst))
        if UserDefaults.standard.bool(forKey: relaunchPendingKey) {
            UserDefaults.standard.removeObject(forKey: relaunchPendingKey)
            Telemetry.onboarding(.relaunchDone)
        }
        Task.detached(priority: .utility) { await client.start() }
        diagnostics = TelemetryDiagnosticsSubscriber()
        _ = NetworkTypeMonitor.shared.current   // start watching now, so the first session knows its network
    }

    /// Grants seen by the onboarding window or the permission guide. Only counted for an
    /// install that was shown onboarding, so an upgrade with permissions already on
    /// doesn't look like a fresh grant.
    static func permissionsSeen(screenRecording: Bool, accessibility: Bool) {
        guard Telemetry.hasRecordedOnboarding(.permissionsShown) else { return }
        if screenRecording { Telemetry.onboarding(.screenRecordingGranted) }
        if accessibility { Telemetry.onboarding(.accessibilityGranted) }
    }

    /// Sends the queue before the app quits, waiting at most a moment.
    nonisolated static func flushBeforeExit() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await Telemetry.flush(timeout: 1.5)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }
}

/// "Share usage data" with the turn-off confirmation (Settings).
struct UsageDataToggle: View {
    @State private var enabled = Telemetry.isEnabled
    @State private var confirmOff = false

    var body: some View {
        Toggle("Share usage data", isOn: Binding(get: { enabled }, set: { on in
            if on {
                enabled = true
                Telemetry.setEnabled(true)
            } else {
                confirmOff = true
            }
        }))
        .alert("Turn off usage data?", isPresented: $confirmOff) {
            Button("Keep Sharing", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            Button("Turn Off", role: .destructive) {
                enabled = false
                Telemetry.setEnabled(false)
            }
        } message: {
            Text("Farhand uses anonymous usage, quality and crash data to fix problems and improve connections. Security logging continues either way.")
        }
    }
}
