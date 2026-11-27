import AppKit
import FarhandClient
import FarhandHost
import SwiftUI

/// First-run checklist: permissions with deep links, launch at login, then the QR.
struct OnboardingView: View {
    @EnvironmentObject var host: HostController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var loginError: String?
    #if DEBUG
    @State private var askedScreenRecording = ProcessInfo.processInfo.environment["FARHAND_PREVIEW_SR_HELP"] != nil
    #else
    @State private var askedScreenRecording = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 22)

            VStack(spacing: 0) {
                StepRow(number: 1, done: host.permissions.screenRecording,
                        title: "Screen Recording",
                        detail: "Lets Farhand send your screen to your paired devices.",
                        action: "Allow") {
                    Permissions.requestScreenRecording()
                    askedScreenRecording = true
                } extra: {
                    if askedScreenRecording && !host.permissions.screenRecording { screenRecordingHelp }
                }
                Divider().overlay(Theme.stroke).padding(.leading, 58)
                StepRow(number: 2, done: host.permissions.accessibility,
                        title: "Accessibility",
                        detail: "Lets paired devices move the pointer and type.",
                        action: "Allow") {
                    Permissions.requestAccessibility()
                } extra: { EmptyView() }
                Divider().overlay(Theme.stroke).padding(.leading, 58)
                StepRow(number: 3, done: host.permissions.launchAtLogin,
                        title: "Open at login",
                        detail: "Keeps this Mac reachable after a restart.",
                        action: "Turn on") {
                    do { try Permissions.setLaunchAtLogin(true) } catch { loginError = error.localizedDescription }
                    host.refreshPermissions()
                } extra: {
                    if let loginError {
                        Text(loginError).font(Theme.body(12)).foregroundStyle(Theme.danger)
                    }
                }
            }
            .farhandSurface()

            Spacer(minLength: 20)

            HStack(alignment: .center) {
                Text(host.permissions.allGranted ? "All set." : "You can finish these later from the menu bar.")
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(host.permissions.allGranted ? "Show pairing code" : "Skip for now") {
                    UserDefaults.standard.set(true, forKey: "onboarding.done")
                    openWindow(id: "pair")
                    dismiss()
                }
                .buttonStyle(host.permissions.allGranted ? AnyButtonStyle(AccentButtonStyle()) : AnyButtonStyle(QuietButtonStyle()))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 40)       // clears the traffic lights (hidden title bar)
        .padding(.bottom, 24)
        .frame(width: 520, height: 480)
        .background(Theme.background)
        .preferredColorScheme(.dark)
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
                Text("Three steps so your iPhone or another Mac can control this one.")
                    .font(Theme.body(13)).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    /// Shown after "Allow" until the grant is seen. macOS only reports a new Screen
    /// Recording grant to a fresh process, so this also offers the relaunch.
    private var screenRecordingHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Turn on Farhand in System Settings, then reopen it. If Farhand isn't listed, click + and add it.")
                .font(Theme.body(12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Reopen Farhand") { Self.relaunch() }.buttonStyle(PillButtonStyle())
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                .buttonStyle(QuietButtonStyle(compact: true))
            }
        }
        .padding(.top, 10)
    }

    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// One numbered checklist row. Done rows swap the button for a teal check.
private struct StepRow<Extra: View>: View {
    let number: Int
    let done: Bool
    let title: String
    let detail: String
    let action: String
    let perform: () -> Void
    @ViewBuilder let extra: () -> Extra

    init(number: Int, done: Bool, title: String, detail: String, action: String,
         perform: @escaping () -> Void, @ViewBuilder extra: @escaping () -> Extra) {
        self.number = number; self.done = done; self.title = title; self.detail = detail
        self.action = action; self.perform = perform; self.extra = extra
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Circle().fill(done ? Theme.accent : Theme.surfaceRaised)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.background)
                } else {
                    Text("\(number)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text(detail).font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                extra()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if done {
                Text("Done").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accent)
                    .frame(height: 26)
            } else {
                Button(action, action: perform).buttonStyle(PillButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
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
