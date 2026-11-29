import AppKit
import Combine
import FarhandClient
import FarhandCore
import FarhandHost
import SwiftUI

/// First-run setup. One button walks every missing permission with the docked
/// System Settings guide; the list only shows where things stand.
struct OnboardingView: View {
    @EnvironmentObject var host: HostController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var loginError: String?
    /// Screen Recording granted but not yet visible to this process (needs a relaunch).
    @State private var screenRecordingPending = false
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var permissionsGranted: Bool { host.permissions.screenRecording && host.permissions.accessibility }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 22)

            VStack(spacing: 0) {
                StepRow(number: 1, state: state(host.permissions.screenRecording, pending: screenRecordingPending),
                        title: PermissionGuide.Kind.screenRecording.title,
                        detail: "Lets Farhand send your screen to your paired devices.")
                Divider().padding(.leading, 58)
                StepRow(number: 2, state: state(host.permissions.accessibility),
                        title: PermissionGuide.Kind.accessibility.title,
                        detail: "Lets paired devices move the pointer and type.")
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))

            Toggle("Open Farhand at login", isOn: Binding(get: { host.permissions.launchAtLogin }, set: { on in
                do { try Permissions.setLaunchAtLogin(on); loginError = nil } catch { loginError = error.localizedDescription }
                host.refreshPermissions()
            }))
            .toggleStyle(.checkbox)
            .padding(.top, 16)
            if let loginError {
                Text(loginError).font(.callout).foregroundStyle(Color.red).padding(.top, 4)
            }

            // Only true when it is: the switch is in Settings ▸ Privacy.
            if Telemetry.isEnabled {
                HStack(spacing: 4) {
                    Text("Shares anonymous usage data to improve Farhand.")
                    Link("Privacy", destination: AppTelemetry.privacyURL)
                }
                .font(.footnote)
                .foregroundStyle(Color.secondary)
                .padding(.top, 24)
            }
            Color.clear.frame(height: 16)

            HStack(alignment: .center) {
                if !permissionsGranted {
                    Button("Later") {
                        Telemetry.onboarding(.skipped)
                        UserDefaults.standard.set(true, forKey: "onboarding.done")
                        dismiss()
                    }
                }
                Spacer()
                primaryButton
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 40)       // clears the traffic lights (hidden title bar)
        .padding(.bottom, 24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            Telemetry.onboarding(.permissionsShown)
            refresh()
        }
        .onReceive(tick) { _ in refresh() }
    }

    @ViewBuilder private var primaryButton: some View {
        if permissionsGranted {
            Button("Show Pairing Code") {
                UserDefaults.standard.set(true, forKey: "onboarding.done")
                openWindow(id: "pair")
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        } else if screenRecordingPending {
            Button("Reopen Farhand") { PermissionGuide.shared.relaunch() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        } else {
            Button("Allow Access") {
                PermissionGuide.shared.startAll()
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func refresh() {
        host.refreshPermissions()
        screenRecordingPending = !host.permissions.screenRecording && PermissionGuide.screenRecordingGrantedLive()
        AppTelemetry.permissionsSeen(screenRecording: host.permissions.screenRecording || screenRecordingPending,
                                     accessibility: host.permissions.accessibility)
    }

    private func state(_ granted: Bool, pending: Bool = false) -> StepState {
        granted ? .done : pending ? .pending : .todo
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Set up Farhand").font(.title2.weight(.semibold)).foregroundStyle(Color.primary)
                Text("Farhand needs two permissions to share this Mac.")
                    .font(.body).foregroundStyle(Color.secondary)
            }
        }
    }

    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

enum StepState { case todo, pending, done }

private struct StepBadge: View {
    let number: Int
    let state: StepState
    var body: some View {
        Image(systemName: state == .done ? "checkmark.circle.fill" : "\(number).circle")
            .font(.system(size: 22))
            .foregroundStyle(state == .done ? Color.green : Color.secondary)
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
    }
}

/// One numbered status row; the guide does the granting.
private struct StepRow: View {
    let number: Int
    let state: StepState
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            StepBadge(number: number, state: state)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Color.primary)
                Text(detail).font(.callout).foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                switch state {
                case .done: EmptyView()   // the green check says it
                case .pending: Text("Reopen to finish").foregroundStyle(Color.orange)
                case .todo: Text("Needed").foregroundStyle(Color.secondary)
                }
            }
            .font(.callout)
            .frame(height: 26)
        }
        .padding(16)
    }
}
