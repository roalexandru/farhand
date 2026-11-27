import FarhandClient
import FarhandCore
import FarhandHost
import SwiftUI

struct MenuContent: View {
    @EnvironmentObject var host: HostController
    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            status
            if host.isLive || host.controllingPeer != nil {
                Button {
                    host.endSession(.user, now: true)
                } label: {
                    Label(host.hotkeyProblem == nil ? "End Session  \(GlobalHotkey.displayString)" : "End Session", systemImage: "xmark.circle.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.controlled)
            }
            Toggle("Pause remote control", isOn: $host.paused)
            if host.paused && host.pausedByHotkey {
                Text("Stopped with \(GlobalHotkey.displayString). Remote control stays off until you turn Pause off.")
                    .font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
            }
            if let problem = host.hotkeyProblem {
                Label("Emergency shortcut unavailable: \(problem). Use End Session or Pause here.", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.body(11)).foregroundStyle(Theme.controlled)
            }

            if !host.permissions.allGranted {
                Button { openWindow(id: "onboarding") } label: {
                    Label("Finish setup…", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.controlled)
                }.buttonStyle(.plain)
            }

            Divider()
            Button("Pair New Device…") { openWindow(id: "pair") }.buttonStyle(.plain)

            if !host.clients.isEmpty {
                Text("Paired devices").font(Theme.body(11)).foregroundStyle(Theme.textTertiary)
                ForEach(host.clients) { c in
                    HStack {
                        Image(systemName: c.platform == FHPlatform.ios.rawValue ? "iphone" : "laptopcomputer")
                        Text(c.name)
                        Spacer()
                        Button("Revoke") { host.revoke(c) }.buttonStyle(.link).foregroundStyle(Theme.danger)
                    }
                    .font(Theme.body(13))
                }
            }

            Divider()
            Button("Connect to a Mac…") { openWindow(id: "connect") }.buttonStyle(.plain)
            Divider()
            HStack {
                Button("Settings…") { openSettings(); NSApp.activate() }.buttonStyle(.plain)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 300)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(statusTitle).font(.system(size: 13, weight: .semibold))
                if let sub = statusSubtitle { Text(sub).font(Theme.body(11)).foregroundStyle(Theme.textSecondary) }
            }
        }
    }

    private var statusColor: Color {
        if host.isLive { return Theme.controlled }
        if host.paused { return Theme.textTertiary }
        if case .connected = host.signaling { return Theme.accent }
        return Theme.textTertiary
    }

    private var statusTitle: String {
        if let p = host.controllingPeer { return host.isLive ? "Controlled from \(p.name)" : "\(p.name) is connecting…" }
        if host.paused { return host.pausedByHotkey ? "Stopped by emergency shortcut" : "Paused" }
        switch host.signaling {
        case .connected: return "Ready"
        case .connecting, .idle: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .rejected(let m): return "Not allowed: \(m)"
        case .closed: return "Offline"
        }
    }

    private var statusSubtitle: String? {
        if host.isLive {
            let s = host.stats
            var parts: [String] = []
            if let w = s.width, let h = s.height { parts.append("\(w)×\(h)") }
            if let f = s.fps { parts.append("\(Int(f)) fps") }
            if s.path == .relayed { parts.append("Relayed") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        if let e = host.lastError { return e }
        if host.paused { return "Turn off Pause to let your devices connect" }
        return host.permissions.allGranted ? "Your paired devices can connect" : "Permissions needed"
    }
}

struct SettingsView: View {
    @EnvironmentObject var host: HostController
    @AppStorage("client.swapCtrlCmd") private var swapCtrlCmd = false
    @AppStorage("client.forceRelay") private var forceRelay = false
    @AppStorage("client.passSystemShortcuts") private var passSystemShortcuts = false
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("This Mac") {
                Toggle("Open at login", isOn: Binding(get: { host.permissions.launchAtLogin }, set: { on in
                    do { try Permissions.setLaunchAtLogin(on) } catch { loginError = error.localizedDescription }
                    host.refreshPermissions()
                }))
                if let loginError { Text(loginError).foregroundStyle(Theme.danger) }
                Toggle("Keep this Mac awake for remote control", isOn: $host.keepAwake)
                Text("Prevents idle sleep while remote control isn't paused; the display can still turn off. A sleeping Mac can't be reached.")
                    .font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
                LabeledContent("Emergency stop shortcut", value: host.hotkeyProblem == nil ? GlobalHotkey.displayString : "Unavailable")
                Text(host.hotkeyProblem.map { "Not registered: \($0)." }
                     ?? "Ends the session and pauses remote control until you turn Pause off.")
                    .font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
                LabeledContent("Device ID", value: String(host.identity.deviceID.prefix(16)))
                    .font(Theme.mono(12))
            }
            Section("Controlling other Macs") {
                Toggle("Use Ctrl as ⌘", isOn: $swapCtrlCmd)
                Toggle("Send ⌘Tab and system shortcuts", isOn: $passSystemShortcuts)
                Toggle("Always relay through TURN (testing)", isOn: $forceRelay)
            }
            Section {
                Button("Check for Updates…") { AppServices.shared.updater.checkForUpdates() }
                    .disabled(!AppServices.shared.updater.isConfigured)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .padding(.vertical, 8)
    }
}
