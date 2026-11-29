import FarhandClient
import FarhandCore
import FarhandHost
import SwiftUI

/// The menu bar menu: a native macOS menu (MenuBarExtra, menu style). The top half is
/// about sharing this Mac, the bottom half reaches the Macs this one controls.
struct MenuContent: View {
    @EnvironmentObject var host: HostController
    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// Macs listed in the menu; the rest are in the Your Macs window.
    static let recentCount = 3

    var body: some View {
        Text(statusTitle)
        if let detail = statusDetail { Text(detail) }

        if host.isLive || host.controllingPeer != nil {
            Button("End Session") { host.endSession(.user, now: true) }
                .keyboardShortcut(host.hotkeyProblem == nil ? KeyboardShortcut(".", modifiers: [.control, .option, .command]) : nil)
        }
        if host.isLive && host.bannerHidden {
            Button("Show Session Banner") { host.showBanner() }
        }
        Toggle("Pause Sharing", isOn: Binding(get: { host.paused }, set: { host.paused = $0 }))
        if !host.permissions.allGranted {
            Button("Finish Setup…") { open("onboarding") }
        }
        Button("Pair New Device…") { open("pair") }
        if !host.clients.isEmpty {
            Menu("Paired Devices") {
                ForEach(host.clients) { c in
                    Menu(c.name) {
                        Button("Revoke") { host.revoke(c) }
                    }
                }
            }
        }

        Divider()

        let recent = Array(RecentMacs.sorted(directory.hosts).prefix(Self.recentCount))
        if !recent.isEmpty {
            Section("Connect To") {
                ForEach(recent) { row in macItem(row) }
            }
        }
        Button(directory.hosts.isEmpty ? "Add a Mac…" : "Your Macs…") { open("macs") }
            .keyboardShortcut("o", modifiers: .command)

        Divider()

        Button("Settings…") { openSettings(); NSApp.activate() }
            .keyboardShortcut(",", modifiers: .command)
        Button("Quit Farhand") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    /// A Mac: choosing it connects; with ⌥ held it opens a terminal instead.
    @ViewBuilder private func macItem(_ row: ClientDirectory.HostRow) -> some View {
        let offline = row.online == false
        let connect = Button(offline ? "\(row.peer.name) (Offline)" : row.peer.name) {
            openWindow(id: "remote", value: row.id); NSApp.activate()
        }
        .disabled(offline)
        if #available(macOS 15.0, *) {
            connect.modifierKeyAlternate(.option) {
                Button("Terminal on \(row.peer.name)") { openWindow(id: "terminal", value: row.id); NSApp.activate() }
                    .disabled(offline)
            }
        } else {
            connect
        }
    }

    private func open(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }

    private var statusTitle: String {
        if let p = host.controllingPeer {
            if host.isLive { return host.terminalActive ? "Terminal open from \(p.name)" : "Controlled from \(p.name)" }
            return "\(p.name) is connecting…"
        }
        if host.paused { return host.pausedByHotkey ? "Stopped by emergency shortcut" : "Paused" }
        if !host.permissions.allGranted { return "Setup needed" }
        switch host.signaling {
        case .connected: return "Ready"
        case .connecting, .idle: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .rejected(let m): return "Not allowed: \(m)"
        case .closed: return "Offline"
        }
    }

    /// One short line under the status, only when there's something to say.
    private var statusDetail: String? {
        if host.isLive {
            let s = host.stats
            var parts: [String] = []
            if let w = s.width, let h = s.height { parts.append("\(w)×\(h)") }
            if let f = s.fps { parts.append("\(Int(f)) fps") }
            if PathBadge.isShown(s.route) { parts.append(s.route.label) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        if let problem = host.hotkeyProblem { return "\(GlobalHotkey.displayString) unavailable: \(problem)" }
        return host.lastError
    }
}
