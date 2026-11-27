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
        VStack(alignment: .leading, spacing: 2) {
            status.padding(.horizontal, 8).padding(.vertical, 4)
            if host.isLive || host.controllingPeer != nil {
                Button {
                    host.endSession(.user, now: true)
                } label: {
                    Label(host.hotkeyProblem == nil ? "End Session  \(GlobalHotkey.displayString)" : "End Session", systemImage: "xmark.circle.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.controlled)
                .padding(.horizontal, 8).padding(.vertical, 4)
            }
            Button { host.paused.toggle() } label: {
                MenuRowLabel("Pause remote control", checked: host.paused)
            }
            .buttonStyle(MenuRowStyle())
            if host.paused && host.pausedByHotkey {
                note("Stopped with \(GlobalHotkey.displayString). Remote control stays off until you turn Pause off.")
            }
            if let problem = host.hotkeyProblem {
                Label("Emergency shortcut unavailable: \(problem). Use End Session or Pause here.", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.body(11)).foregroundStyle(Theme.controlled)
                    .padding(.horizontal, 8)
            }
            if !host.permissions.allGranted {
                Button { openWindow(id: "onboarding") } label: {
                    MenuRowLabel("Finish setup…", symbol: "exclamationmark.triangle.fill", tint: Theme.controlled)
                }
                .buttonStyle(MenuRowStyle())
            }

            separator
            Button { openWindow(id: "pair") } label: { MenuRowLabel("Pair New Device…") }
                .buttonStyle(MenuRowStyle())

            if !host.clients.isEmpty {
                Text("Paired devices").font(Theme.body(11)).foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 8).padding(.top, 4)
                ForEach(host.clients) { c in
                    PairedDeviceRow(client: c) { host.revoke(c) }
                }
            }

            separator
            Button { openWindow(id: "connect") } label: { MenuRowLabel("Connect to a Mac…") }
                .buttonStyle(MenuRowStyle())
            separator
            Button { openSettings(); NSApp.activate() } label: { MenuRowLabel("Settings…", shortcut: "⌘,") }
                .buttonStyle(MenuRowStyle())
                .keyboardShortcut(",", modifiers: .command)
            Button { NSApp.terminate(nil) } label: { MenuRowLabel("Quit Farhand", shortcut: "⌘Q") }
                .buttonStyle(MenuRowStyle())
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 6).padding(.vertical, 8)
        .frame(width: 300)
        .preferredColorScheme(.dark)
    }

    private var separator: some View {
        Divider().padding(.horizontal, 8).padding(.vertical, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8).padding(.bottom, 4)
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
        if let p = host.controllingPeer {
            if host.isLive { return host.terminalActive ? "Terminal open from \(p.name)" : "Controlled from \(p.name)" }
            return "\(p.name) is connecting…"
        }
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
            if host.terminalActive && parts.isEmpty { parts.append("Terminal session") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        if let e = host.lastError { return e }
        if host.paused { return "Turn off Pause to let your devices connect" }
        return host.permissions.allGranted ? "Your paired devices can connect" : "Permissions needed"
    }
}

/// A row in the menu bar popup that behaves like a menu item: full width, highlighted
/// under the pointer (teal, like the rest of Farhand), darker while pressed.
struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MenuRow(configuration: configuration)
    }

    private struct MenuRow: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let lit = hovering && isEnabled
            configuration.label
                .environment(\.menuRowHighlighted, lit)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(lit ? Theme.accent.opacity(configuration.isPressed ? 0.7 : 0.9) : .clear)
                )
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

private struct MenuRowHighlightedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var menuRowHighlighted: Bool {
        get { self[MenuRowHighlightedKey.self] }
        set { self[MenuRowHighlightedKey.self] = newValue }
    }
}

/// Title with an optional leading checkmark or symbol and a trailing shortcut hint.
struct MenuRowLabel: View {
    let title: String
    var checked: Bool?
    var symbol: String?
    var tint: Color?
    var shortcut: String?
    @Environment(\.menuRowHighlighted) private var lit

    init(_ title: String, checked: Bool? = nil, symbol: String? = nil, tint: Color? = nil, shortcut: String? = nil) {
        self.title = title
        self.checked = checked
        self.symbol = symbol
        self.tint = tint
        self.shortcut = shortcut
    }

    var body: some View {
        HStack(spacing: 6) {
            if let checked {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    .frame(width: 14).opacity(checked ? 1 : 0)
            }
            if let symbol {
                Image(systemName: symbol).font(.system(size: 12)).frame(width: 14)
                    .foregroundStyle(lit ? Theme.background : (tint ?? Theme.textPrimary))
            }
            Text(title)
            Spacer(minLength: 8)
            if let shortcut {
                Text(shortcut).foregroundStyle(lit ? Theme.background.opacity(0.7) : Theme.textTertiary)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(lit ? Theme.background : (tint ?? Theme.textPrimary))
    }
}

/// A paired device: a quiet highlight under the pointer and a Revoke pill that turns red when you point at it.
struct PairedDeviceRow: View {
    let client: TrustedPeer
    var onRevoke: () -> Void
    @State private var hovering = false
    @State private var revokeHover = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: client.platform == FHPlatform.ios.rawValue ? "iphone" : "laptopcomputer")
                .frame(width: 14)
            Text(client.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button(action: onRevoke) {
                Text("Revoke").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(revokeHover ? Color.white : Theme.danger)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(revokeHover ? Theme.danger : Theme.danger.opacity(hovering ? 0.14 : 0)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { revokeHover = $0 }
            .accessibilityLabel("Revoke \(client.name)")
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.textPrimary)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(hovering ? 0.08 : 0)))
        .onHover { hovering = $0 }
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
                Toggle("Allow terminal access", isOn: $host.allowTerminal)
                Text("Lets your paired devices open a shell on this Mac, with your user account's access. The session indicator shows while one is open.")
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
            Section("Privacy") {
                UsageDataToggle()
                HStack(spacing: 4) {
                    Text("Anonymous usage, quality and crash data.")
                    Link("Privacy", destination: AppTelemetry.privacyURL)
                }
                .font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
            }
            Section {
                Button("Check for Updates…") {
                    Telemetry.feature(.checkUpdates)
                    AppServices.shared.updater.checkForUpdates()
                }
                .disabled(!AppServices.shared.updater.isConfigured)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .padding(.vertical, 8)
        .onChange(of: swapCtrlCmd) { _, on in if on { Telemetry.feature(.ctrlCmdSwapOn) } }
        .onChange(of: forceRelay) { _, on in if on { Telemetry.feature(.alwaysRelayOn) } }
    }
}
