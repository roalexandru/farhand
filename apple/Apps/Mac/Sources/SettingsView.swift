import AppKit
import FarhandClient
import FarhandCore
import FarhandHost
import SwiftUI

/// Farhand ▸ Settings… (⌘,): a standard tabbed macOS settings window.
struct SettingsView: View {
    /// Opens on the tab used last, like other Mac apps' settings.
    @AppStorage("settings.tab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            DevicesSettings()
                .tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }.tag("devices")
            RemoteControlSettings()
                .tabItem { Label("Controlling", systemImage: "keyboard") }.tag("remote")
            PrivacySettings()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }.tag("privacy")
        }
        .frame(width: 540)
    }
}

extension View {
    /// A settings tab sized to its content, like first-party settings windows (no
    /// scrolling, no empty space): the window resizes when the tab changes.
    fileprivate func settingsTab() -> some View {
        scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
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
                    Text("Open at login")
                }
                if let loginError { Text(loginError).font(.subheadline).foregroundStyle(Color.red) }
                Toggle(isOn: $host.keepAwake) {
                    Text("Keep this Mac awake while sharing")
                }
                Toggle(isOn: $host.allowRouterMapping) {
                    Text("Use router port mapping")
                }
            } header: {
                Text("This Mac")
            }

            Section {
                Toggle(isOn: $host.allowTerminal) {
                    SettingLabel("Allow terminal access", detail: "Paired devices can open a shell as you.")
                }
                Toggle(isOn: $host.allowFileTransfer) {
                    Text("Allow file transfer")
                }
                Toggle(isOn: $host.allowResolutionChange) {
                    Text("Allow devices to change the resolution")
                }
                LabeledContent {
                    Text(host.hotkeyProblem == nil ? GlobalHotkey.displayString : "Unavailable")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(host.hotkeyProblem == nil ? Color.primary : Color.orange)
                } label: {
                    SettingLabel("Emergency stop", detail: host.hotkeyProblem.map { "Unavailable: \($0). Use End Session in the menu." }
                                    ?? "Ends the session and pauses sharing.")
                }
            } header: {
                Text("Safety")
            }

            UpdatesSection()
        }
        .formStyle(.grouped)
        .settingsTab()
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
                Button("Your Macs…") { openWindow(id: "macs"); NSApp.activate() }
            } header: {
                Text("Macs you can control")
            }

            IdentitySection()
        }
        .formStyle(.grouped)
        .settingsTab()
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
        Text(text).font(.callout).foregroundStyle(Color.secondary)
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
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.secondary).frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.subheadline).foregroundStyle(Color.secondary)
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
                    Text("Use Ctrl as ⌘")
                }
                Toggle(isOn: $passSystemShortcuts) {
                    Text("Send ⌘Tab and system shortcuts")
                }
            } header: {
                Text("Keyboard")
            }

            Section {
                Toggle(isOn: $forceRelay) {
                    Text("Always use relay server")
                }
                Toggle(isOn: $useHEVC) {
                    Text("Use HEVC video")
                }
            } header: {
                Text("Advanced")
            }
        }
        .formStyle(.grouped)
        .settingsTab()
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
                Link(destination: AppTelemetry.privacyURL) {
                    HStack {
                        Text("Privacy Policy")
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } header: {
                Text("Usage Data")
            } footer: {
                footer("Never includes your screen, keystrokes, clipboard or terminal.")
            }
        }
        .formStyle(.grouped)
        .settingsTab()
    }
}

// MARK: Updates and identity (in General and Devices)

private struct UpdatesSection: View {
    private let updater = AppServices.shared.updater
    @State private var autoInstall = AppServices.shared.updater.automaticallyInstalls

    var body: some View {
        Section {
            LabeledContent("Version", value: Self.version)
            Toggle("Install updates automatically", isOn: Binding(get: { autoInstall }, set: { on in
                updater.automaticallyInstalls = on
                autoInstall = updater.automaticallyInstalls
            }))
            .disabled(!updater.isConfigured)
            Button("Check for Updates…") {
                Telemetry.feature(.checkUpdates)
                updater.checkForUpdates()
            }
            .disabled(!updater.isConfigured)
        } header: {
            Text("Updates")
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}

private struct IdentitySection: View {
    @EnvironmentObject var directory: ClientDirectory

    var body: some View {
        Section {
            LabeledContent("Name", value: directory.deviceName)
            LabeledContent("ID") {
                Text(directory.ownFingerprint).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            }
        } header: {
            Text("This Mac")
        } footer: {
            footer("Other devices show this ID while pairing.")
        }
    }
}

// MARK: building blocks

private func footer(_ text: String) -> some View {
    Text(text).font(.subheadline).foregroundStyle(Color.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
}

/// A setting's title with one short line under it, as in System Settings.
private struct SettingLabel: View {
    let title: String
    let detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
