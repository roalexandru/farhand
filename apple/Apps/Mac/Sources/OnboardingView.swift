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
                .padding(.horizontal, 28)

            Form {
                Section {
                    StepRow(number: 1, state: state(host.permissions.screenRecording, pending: screenRecordingPending),
                            title: PermissionGuide.Kind.screenRecording.title,
                            detail: "Lets Farhand send your screen to your paired devices.")
                    StepRow(number: 2, state: state(host.permissions.accessibility),
                            title: PermissionGuide.Kind.accessibility.title,
                            detail: "Lets paired devices move the pointer and type.")
                }
                Section {
                    Toggle("Open Farhand at login", isOn: Binding(get: { host.permissions.launchAtLogin }, set: { on in
                        setLaunchAtLogin(on)
                    }))
                } footer: {
                    if let loginError { Text(loginError).foregroundStyle(Color.red) }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)

            VStack(alignment: .leading, spacing: 0) {
                // Only true when it is: the switch is in Settings ▸ Privacy.
                if Telemetry.isEnabled {
                    HStack(spacing: 4) {
                        Text("Shares anonymous usage data to improve Farhand.")
                        Link("Privacy", destination: AppTelemetry.privacyURL)
                    }
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .padding(.bottom, 16)
                }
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
        }
        .padding(.top, 40)       // clears the traffic lights (hidden title bar)
        .padding(.bottom, 24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            Telemetry.onboarding(.permissionsShown)
            defaultLaunchAtLogin()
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

    private func setLaunchAtLogin(_ on: Bool) {
        do { try Permissions.setLaunchAtLogin(on); loginError = nil } catch { loginError = error.localizedDescription }
        host.refreshPermissions()
    }

    /// A host is only useful if it's there after a restart, so setup turns "Open at
    /// login" on once; unticking it here or in Settings sticks. Not in Debug builds,
    /// which would add the development app to this Mac's login items.
    private func defaultLaunchAtLogin() {
        #if !DEBUG
        let key = "onboarding.loginDefaulted"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if !host.permissions.launchAtLogin { setLaunchAtLogin(true) }
        #endif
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
        .padding(.vertical, 4)
    }
}
