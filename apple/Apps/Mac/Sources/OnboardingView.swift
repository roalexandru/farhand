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
                        title: "Screen Recording",
                        detail: "Lets Farhand send your screen to your paired devices.")
                Divider().overlay(Theme.stroke).padding(.leading, 58)
                StepRow(number: 2, state: state(host.permissions.accessibility),
                        title: "Accessibility",
                        detail: "Lets paired devices move the pointer and type.")
                Divider().overlay(Theme.stroke).padding(.leading, 58)
                HStack(alignment: .top, spacing: 16) {
                    StepBadge(number: 3, state: host.permissions.launchAtLogin ? .done : .todo)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Open at login").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        Text("Keeps this Mac reachable after a restart.").font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
                        if let loginError {
                            Text(loginError).font(Theme.body(12)).foregroundStyle(Theme.danger)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Toggle("", isOn: Binding(get: { host.permissions.launchAtLogin }, set: { on in
                        do { try Permissions.setLaunchAtLogin(on); loginError = nil } catch { loginError = error.localizedDescription }
                        host.refreshPermissions()
                    }))
                    .toggleStyle(.switch).tint(Theme.accent).labelsHidden().controlSize(.small)
                }
                .padding(16)
            }
            .farhandSurface()

            Spacer(minLength: 12)

            HStack(spacing: 4) {
                Text("Farhand shares anonymous usage and diagnostics data to improve quality. Change this in Settings.")
                    .fixedSize(horizontal: false, vertical: true)
                Link("Privacy", destination: AppTelemetry.privacyURL)
            }
            .font(Theme.body(11))
            .foregroundStyle(Theme.textTertiary)
            .padding(.bottom, 12)

            HStack(alignment: .center) {
                Button(permissionsGranted ? "" : "Later") {
                    Telemetry.onboarding(.skipped)
                    UserDefaults.standard.set(true, forKey: "onboarding.done")
                    dismiss()
                }
                .buttonStyle(QuietButtonStyle())
                .opacity(permissionsGranted ? 0 : 1)
                .disabled(permissionsGranted)
                Spacer()
                primaryButton
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 40)       // clears the traffic lights (hidden title bar)
        .padding(.bottom, 24)
        .frame(width: 520, height: 480)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .onAppear {
            Telemetry.onboarding(.permissionsShown)
            refresh()
        }
        .onReceive(tick) { _ in refresh() }
    }

    @ViewBuilder private var primaryButton: some View {
        if permissionsGranted {
            Button("Show pairing code") {
                UserDefaults.standard.set(true, forKey: "onboarding.done")
                openWindow(id: "pair")
                dismiss()
            }
            .buttonStyle(AccentButtonStyle())
            .keyboardShortcut(.defaultAction)
        } else if screenRecordingPending {
            Button("Reopen Farhand") { PermissionGuide.shared.relaunch() }
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
        } else {
            Button("Allow access") {
                PermissionGuide.shared.startAll()
                dismiss()
            }
            .buttonStyle(AccentButtonStyle())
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
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 46, height: 46)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("Set up Farhand").font(Theme.title(22)).foregroundStyle(Theme.textPrimary)
                Text("Farhand needs two macOS permissions. We'll walk you through them.")
                    .font(Theme.body(13)).foregroundStyle(Theme.textSecondary)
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
        ZStack {
            Circle().fill(state == .done ? Theme.accent : Theme.surfaceRaised)
            if state == .done {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.background)
            } else {
                Text("\(number)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: 26, height: 26)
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
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text(detail).font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                switch state {
                case .done: Text("On").foregroundStyle(Theme.accent)
                case .pending: Text("Reopen to finish").foregroundStyle(Theme.controlled)
                case .todo: Text("Needed").foregroundStyle(Theme.textTertiary)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .frame(height: 26)
        }
        .padding(16)
    }
}

/// Small teal-tinted capsule for in-row actions.
struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 14).frame(height: 26)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.24 : 0.14), in: Capsule())
    }
}

/// Low-emphasis text button.
struct QuietButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 14, weight: .medium))
            .foregroundStyle(Theme.textSecondary.opacity(configuration.isPressed ? 0.6 : 1))
            .padding(.horizontal, compact ? 6 : 14).frame(height: compact ? 26 : 36)
            .contentShape(Rectangle())
    }
}

/// Lets one button pick its style at runtime.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
