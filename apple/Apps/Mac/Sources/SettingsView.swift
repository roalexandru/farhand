import AppKit
import FarhandClient
import FarhandCore
import FarhandHost
import SwiftUI

/// Farhand ▸ Settings… (⌘,): a standard tabbed macOS settings window.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            DevicesSettings()
                .tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }
            RemoteControlSettings()
                .tabItem { Label("Remote Control", systemImage: "keyboard") }
            PrivacySettings()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
            AboutSettings()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 540)
        .preferredColorScheme(.dark)
    }
}

// MARK: General (this Mac as a host)

private struct GeneralSettings: View {
    @EnvironmentObject var host: HostController
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { host.permissions.launchAtLogin }, set: { on in
                    do { try Permissions.setLaunchAtLogin(on) } catch { loginError = error.localizedDescription }
                    host.refreshPermissions()
                })) {
                    SettingLabel("Open at login", symbol: "power", color: .gray,
                                 detail: "So your devices can reach this Mac after a restart.")
                }
                if let loginError { Text(loginError).font(Theme.body(11)).foregroundStyle(Theme.danger) }
                Toggle(isOn: $host.keepAwake) {
                    SettingLabel("Keep this Mac awake", symbol: "cup.and.saucer.fill", color: .brown,
                                 detail: "Prevents idle sleep while remote control isn't paused. The display can still turn off. A sleeping Mac can't be reached.")
                }
                Toggle(isOn: $host.allowRouterMapping) {
                    SettingLabel("Allow direct connections through the router", symbol: "network", color: .teal,
                                 detail: "During a session, asks your router (UPnP or NAT-PMP) to open a port so devices on other networks connect directly instead of through the relay. Closed when the session ends.")
                }
            } header: {
                Text("This Mac")
            }

            Section {
                Toggle(isOn: $host.allowTerminal) {
                    SettingLabel("Allow terminal access", symbol: "terminal.fill", color: Color(hex: 0x3A3F47),
                                 detail: "Paired devices can open a shell on this Mac with your user account's access. The amber indicator shows while one is open.")
                }
                Toggle(isOn: $host.allowFileTransfer) {
                    SettingLabel("Allow file transfer", symbol: "doc.on.doc.fill", color: .blue,
                                 detail: "Paired devices can send files to your Downloads folder and fetch what you copied on this Mac (files, an image or text) during a session.")
                }
                Toggle(isOn: $host.allowResolutionChange) {
                    SettingLabel("Allow devices to change the resolution", symbol: "rectangle.dashed", color: .purple,
                                 detail: "A paired device can run the shown display at a resolution that suits its screen during a session. Your own resolution comes back when the session ends or Farhand quits.")
                }
                LabeledContent {
                    Text(host.hotkeyProblem == nil ? GlobalHotkey.displayString : "Unavailable")
                        .font(Theme.mono(13))
                        .foregroundStyle(host.hotkeyProblem == nil ? Theme.textPrimary : Theme.controlled)
                } label: {
                    SettingLabel("Emergency stop", symbol: "stop.circle.fill", color: .red,
                                 detail: host.hotkeyProblem.map { "Shortcut not registered: \($0). Use End Session in the menu bar instead." }
                                    ?? "Press it anywhere to end a session and pause remote control until you turn Pause off.")
                }
            } header: {
                Text("Safety")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Devices (both directions)

private struct DevicesSettings: View {
    @EnvironmentObject var host: HostController
    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.openWindow) private var openWindow
    @State private var revoking: TrustedPeer?
    @State private var forgetting: TrustedPeer?

    var body: some View {
        Form {
            Section {
                if host.clients.isEmpty {
                    emptyRow("No devices can control this Mac yet.")
                } else {
                    ForEach(host.clients) { c in
                        DeviceRow(name: c.name,
                                  symbol: c.platform == FHPlatform.ios.rawValue ? "iphone" : "laptopcomputer",
                                  detail: "Paired \(c.pairedAt.formatted(date: .abbreviated, time: .omitted))",
                                  action: "Revoke…") { revoking = c }
                    }
                }
                Button("Pair New Device…") { openWindow(id: "pair"); NSApp.activate() }
            } header: {
                Text("Devices that can control this Mac")
            } footer: {
                footer("A revoked device is disconnected right away and has to pair again to come back.")
            }

            Section {
                if directory.hosts.isEmpty {
                    emptyRow("You haven't paired with another Mac.")
                } else {
                    ForEach(directory.hosts) { row in
                        DeviceRow(name: row.peer.name, symbol: "desktopcomputer",
                                  detail: macDetail(row), action: "Forget…") { forgetting = row.peer }
                    }
                }
                Button("Connect to a Mac…") { openWindow(id: "connect"); NSApp.activate() }
            } header: {
                Text("Macs you can control")
            }
        }
        .formStyle(.grouped)
        .task { await directory.refresh() }
        .alert(revoking.map { "Revoke \($0.name)?" } ?? "", isPresented: present($revoking), presenting: revoking) { peer in
            Button("Cancel", role: .cancel) {}
            Button("Revoke", role: .destructive) { host.revoke(peer) }
        } message: { _ in
            Text("It will be disconnected now and can't control this Mac until you pair it again.")
        }
        .alert(forgetting.map { "Forget \($0.name)?" } ?? "", isPresented: present($forgetting), presenting: forgetting) { peer in
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) { directory.forget(peer) }
        } message: { _ in
            Text("You'll need a new pairing code from that Mac to connect again.")
        }
    }

    private func present(_ item: Binding<TrustedPeer?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text).font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
    }

    private func macDetail(_ row: ClientDirectory.HostRow) -> String {
        let paired = "Paired \(row.peer.pairedAt.formatted(date: .abbreviated, time: .omitted))"
        switch row.online {
        case true?: return "Online · \(paired)"
        case false?: return "Offline · \(paired)"
        case nil: return paired
        }
    }
}

private struct DeviceRow: View {
    let name: String
    let symbol: String
    let detail: String
    let action: String
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            SettingIcon(symbol: symbol, color: Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            Button(action, role: .destructive, action: onAction)
                .accessibilityLabel("\(action.dropLast()) \(name)")
        }
    }
}

// MARK: Remote Control (this Mac controlling another)

private struct RemoteControlSettings: View {
    @AppStorage("client.swapCtrlCmd") private var swapCtrlCmd = false
    @AppStorage("client.passSystemShortcuts") private var passSystemShortcuts = false
    @AppStorage("client.forceRelay") private var forceRelay = false
    @AppStorage(HEVCSupport.preferenceKey) private var useHEVC = true

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $swapCtrlCmd) {
                    SettingLabel("Use Ctrl as ⌘", symbol: "command", color: .indigo,
                                 detail: "For PC keyboards: Ctrl+C on your keyboard sends ⌘C to the other Mac.")
                }
                Toggle(isOn: $passSystemShortcuts) {
                    SettingLabel("Send system shortcuts", symbol: "rectangle.on.rectangle", color: .indigo,
                                 detail: "⌘Tab, ⌘Space and similar go to the other Mac while its window has the keyboard. Needs Accessibility permission on this Mac.")
                }
            } header: {
                Text("Keyboard")
            } footer: {
                footer("Applies when you control another Mac from this one.")
            }

            Section {
                Toggle(isOn: $forceRelay) {
                    SettingLabel("Always use relay server", symbol: "arrow.triangle.branch", color: .orange,
                                 detail: "Slower. Only for troubleshooting connections.")
                }
                Toggle(isOn: $useHEVC) {
                    SettingLabel("Use HEVC video", symbol: "textformat.size", color: .teal,
                                 detail: "Sharper text at the same bandwidth. Off: sessions to and from this Mac use H.264.")
                }
            } header: {
                Text("Advanced")
            } footer: {
                footer("Normally this Mac connects straight to the other one and uses the encrypted relay only when it has to. Settings here apply the next time you connect.")
            }
        }
        .formStyle(.grouped)
        .onChange(of: swapCtrlCmd) { _, on in if on { Telemetry.feature(.ctrlCmdSwapOn) } }
        .onChange(of: forceRelay) { _, on in if on { Telemetry.feature(.alwaysRelayOn) } }
    }
}

// MARK: Privacy

private struct PrivacySettings: View {
    var body: some View {
        Form {
            Section {
                UsageDataToggle()
                Text("Anonymous usage, quality and crash data. It never includes your screen, keystrokes, clipboard or terminal.")
                    .font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
                Link(destination: AppTelemetry.privacyURL) {
                    HStack {
                        Text("Privacy Policy")
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } header: {
                Text("Usage Data")
            } footer: {
                footer("Security logging (sign-ins and abuse protection) continues either way.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: About

private struct AboutSettings: View {
    @EnvironmentObject var directory: ClientDirectory
    private let updater = AppServices.shared.updater
    @State private var autoInstall = AppServices.shared.updater.automaticallyInstalls

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Farhand").font(Theme.title(17))
                        Text("Version \(Self.version)").font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("Check for Updates…") {
                        Telemetry.feature(.checkUpdates)
                        updater.checkForUpdates()
                    }
                    .disabled(!updater.isConfigured)
                }
                .padding(.vertical, 4)
                Toggle("Install updates automatically", isOn: Binding(get: { autoInstall }, set: { on in
                    updater.automaticallyInstalls = on
                    autoInstall = updater.automaticallyInstalls
                }))
                .disabled(!updater.isConfigured)
            } footer: {
                footer("Updates download in the background and install the next time Farhand restarts.")
            }
            Section {
                LabeledContent("Device name", value: directory.deviceName)
                LabeledContent("This Mac's ID") {
                    Text(directory.ownFingerprint).font(Theme.mono(12)).textSelection(.enabled)
                }
                Link(destination: URL(string: "https://farhand.pmnotes.ai")!) {
                    HStack {
                        Text("Website")
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } footer: {
                footer("The ID is shown on the other device while pairing, so you can check you're pairing the right one.")
            }
        }
        .formStyle(.grouped)
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}

// MARK: building blocks

private func footer(_ text: String) -> some View {
    Text(text).font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
}

/// System Settings–style label: tinted rounded icon, title, optional explanation.
private struct SettingLabel: View {
    let title: String
    let symbol: String
    let color: Color
    let detail: String?

    init(_ title: String, symbol: String, color: Color, detail: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            SettingIcon(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail).font(Theme.body(11)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct SettingIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
    }
}
