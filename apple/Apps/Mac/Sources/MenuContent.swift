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
        Section("This Mac") {
            Text(statusTitle)
            if let detail = statusDetail { Text(detail) }
            if host.isLive || host.controllingPeer != nil {
                Button("End Session") { host.endSession(.user, now: true) }
                    .keyboardShortcut(host.hotkeyProblem == nil ? KeyboardShortcut(".", modifiers: [.control, .option, .command]) : nil)
            }
            if host.isLive && host.bannerHidden {
                Button("Show Banner") { host.showBanner() }
            }
            // The status line says whether it's paused; the item is the action.
            Button(host.paused ? "Resume Sharing" : "Pause Sharing") { host.paused.toggle() }
            if !host.permissions.allGranted {
                Button("Finish Setup…") { open("onboarding") }
            }
            Button("Pair New Device…") { open("pair") }
            if !host.clients.isEmpty {
                Menu("Paired Devices") {
                    ForEach(host.clients) { c in
                        Menu(c.name) {
                            Button("Revoke…") { confirmRevoke(c) }
                        }
                    }
                }
            }
        }

        Section("Connect To") {
            ForEach(Array(RecentMacs.sorted(directory.hosts).prefix(Self.recentCount))) { row in macItem(row) }
            if !directory.hosts.isEmpty { Divider() }
            Button("Your Macs…") { open("macs") }
                .keyboardShortcut("0", modifiers: .command)
        }

        Divider()

        Button("About Farhand") { AboutPanel.show(); NSApp.activate() }
        Button("Check for Updates…") { AppServices.shared.updater.checkForUpdates(); NSApp.activate() }
        Button("Settings…") { openSettings(); NSApp.activate() }
            .keyboardShortcut(",", modifiers: .command)
        Divider()
        Button("Quit Farhand") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    /// Same question as Settings ▸ Devices asks before revoking.
    private func confirmRevoke(_ peer: TrustedPeer) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Revoke \(peer.name)?"
        alert.informativeText = "It's disconnected now and can't control this Mac until you pair it again."
        alert.addButton(withTitle: "Revoke").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        // The device in control can open this from the menu, but can't confirm it (S2).
        if alert.runModal() == .alertFirstButtonReturn, !InjectedInputGuard.currentEventIsInjected { host.revoke(peer) }
    }

    /// A Mac: choosing it connects; with ⌥ held it opens a terminal instead.
    @ViewBuilder private func macItem(_ row: ClientDirectory.HostRow) -> some View {
        let offline = row.online == false
        // An offline Mac is disabled, with "Offline" as the item's second line.
        let connect = Button {
            openWindow(id: "remote", value: row.id); NSApp.activate()
        } label: {
            Text(row.peer.name)
            if offline { Text(row.unpaired ? ClientDirectory.HostRow.unpairedLabel : "Offline") }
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
        if host.paused { return host.pausedByHotkey ? "Sharing Stopped" : "Sharing Paused" }
        if !host.permissions.allGranted { return "Setup Required" }
        switch host.signaling {
        case .connected: return "Sharing On"
        case .connecting, .idle: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .rejected: return "Can't Connect to Farhand"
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
        if host.paused && host.pausedByHotkey { return "With the emergency shortcut \(GlobalHotkey.displayString)" }
        if let problem = host.hotkeyProblem { return "\(GlobalHotkey.displayString) unavailable: \(problem)" }
        if case .rejected(let m) = host.signaling { return m }
        return host.lastError
    }
}

/// The standard About panel: icon, name, version and copyright, plus one line linking
/// to the website and the licenses (ThirdPartyNotices.txt in the app bundle).
@MainActor
enum AboutPanel {
    static var noticesURL: URL? { Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") }

    static func show() {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: center,
        ]
        let credits = NSMutableAttributedString()
        func link(_ title: String, _ url: URL) {
            var a = base
            a[.link] = url
            credits.append(NSAttributedString(string: title, attributes: a))
        }
        link("Website", URL(string: "https://farhand.pmnotes.ai")!)
        if let noticesURL {
            credits.append(NSAttributedString(string: "  ·  ", attributes: base))
            link("Acknowledgements", noticesURL)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            .applicationVersion: version,
            .version: "",
        ])
    }
}
