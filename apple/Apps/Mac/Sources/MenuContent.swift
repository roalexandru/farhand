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
            sectionHeader("Sharing this Mac")
            HStack(spacing: 8) {
                status
                Spacer(minLength: 8)
                Toggle("Let paired devices connect", isOn: Binding(get: { !host.paused }, set: { host.paused = !$0 }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .tint(Theme.accent)
                    .help(host.paused ? "Paused: turn on to let your devices connect" : "Turn off to pause remote control")
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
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
            if host.isLive && host.bannerHidden {
                Button { host.showBanner() } label: { MenuRowLabel("Show Session Banner", symbol: "rectangle.topthird.inset.filled") }
                    .buttonStyle(MenuRowStyle())
            }
            if host.paused && host.pausedByHotkey {
                note("Stopped with \(GlobalHotkey.displayString). Remote control stays off until you turn it back on.")
            }
            if let problem = host.hotkeyProblem {
                Label("Emergency shortcut unavailable: \(problem). Use End Session or the switch above.", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.body(11)).foregroundStyle(Theme.controlled)
                    .padding(.horizontal, 8)
            }
            if !host.permissions.allGranted {
                Button { openWindow(id: "onboarding") } label: {
                    MenuRowLabel("Finish setup…", symbol: "exclamationmark.triangle.fill", tint: Theme.controlled)
                }
                .buttonStyle(MenuRowStyle())
            }
            Button { openWindow(id: "pair") } label: { MenuRowLabel("Pair a New Device…", symbol: "plus") }
                .buttonStyle(MenuRowStyle())
            if !host.clients.isEmpty {
                Text("Devices that can control this Mac").font(Theme.body(11)).foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 8).padding(.top, 4)
                ForEach(host.clients) { c in
                    PairedDeviceRow(client: c) { host.revoke(c) }
                }
            }

            separator
            sectionHeader("Control another Mac")
            let recent = Array(RecentMacs.sorted(directory.hosts).prefix(Self.recentCount))
            ForEach(recent) { row in
                MenuMacRow(row: row,
                           connect: { openWindow(id: "remote", value: row.id); NSApp.activate() },
                           terminal: { openWindow(id: "terminal", value: row.id); NSApp.activate() })
            }
            Button { openWindow(id: "macs"); NSApp.activate() } label: {
                if directory.hosts.isEmpty {
                    MenuRowLabel("Add a Mac…", symbol: "plus", shortcut: "⌘O")
                } else {
                    MenuRowLabel(directory.hosts.count > recent.count ? "All Your Macs (\(directory.hosts.count))…" : "Open Your Macs…",
                                 symbol: "square.grid.2x2", shortcut: "⌘O")
                }
            }
            .buttonStyle(MenuRowStyle())
            .keyboardShortcut("o", modifiers: .command)

            separator
            Button { openSettings(); NSApp.activate() } label: { MenuRowLabel("Settings…", shortcut: "⌘,") }
                .buttonStyle(MenuRowStyle())
                .keyboardShortcut(",", modifiers: .command)
            Button { NSApp.terminate(nil) } label: { MenuRowLabel("Quit Farhand", shortcut: "⌘Q") }
                .buttonStyle(MenuRowStyle())
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 6).padding(.vertical, 8)
        .frame(width: 320)
        .preferredColorScheme(.dark)
        .task {
            directory.retryTrustStoreIfNeeded()
            await directory.refresh()
        }
    }

    /// Macs listed in the menu; the rest are in the Your Macs window.
    static let recentCount = 3

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold)).tracking(0.4)
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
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
            if PathBadge.isShown(s.route) { parts.append(s.route.label) }
            if host.terminalActive && parts.isEmpty { parts.append("Terminal session") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        if let e = host.lastError { return e }
        if host.paused { return "Turn the switch on to let your devices connect" }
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
                    .accessibilityHidden(true)
            }
            if let symbol {
                Image(systemName: symbol).font(.system(size: 12)).frame(width: 14)
                    .foregroundStyle(lit ? Theme.background : (tint ?? Theme.textPrimary))
                    .accessibilityHidden(true)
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

/// Another Mac in the menu: status, a terminal button and Connect.
struct MenuMacRow: View {
    let row: ClientDirectory.HostRow
    var connect: () -> Void
    var terminal: () -> Void
    @State private var hovering = false

    private var online: Bool { row.online == true }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "desktopcomputer").font(.system(size: 13)).frame(width: 14)
                .foregroundStyle(online ? Theme.accent : Theme.textTertiary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.peer.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(row.online == false ? Theme.textSecondary : Theme.textPrimary)
                Text(row.online == true ? "Online" : row.online == false ? "Offline" : "Checking…")
                    .font(Theme.body(11)).foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 8)
            Button(action: terminal) {
                Image(systemName: "terminal").font(.system(size: 11, weight: .medium))
                    .frame(width: 24, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
            .help("Open a terminal on \(row.peer.name)")
            .accessibilityLabel("Terminal on \(row.peer.name)")
            .disabled(row.online == false)
            Button(action: connect) {
                Text("Connect").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(row.online == false ? Theme.textTertiary : Theme.background)
                    .padding(.horizontal, 10).frame(height: 22)
                    .background(Capsule().fill(row.online == false ? Theme.surfaceRaised : Theme.accent))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Connect to \(row.peer.name)")
            .disabled(row.online == false)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(hovering ? 0.08 : 0)))
        .onHover { hovering = $0 }
    }
}
