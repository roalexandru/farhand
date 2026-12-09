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
                    SettingLabel("Allow terminal access", detail: "Paired devices can open a shell as you, also while this Mac is locked. Off doesn't stop a device that controls the screen from using Terminal itself.")
                }
                Toggle(isOn: $host.allowFileTransfer) {
                    Text("Allow file transfer")
                }
                Toggle(isOn: $host.shareClipboard) {
                    SettingLabel("Share clipboard with devices", detail: "Text you copy here goes to the device controlling this Mac, and that device can set or fetch this Mac's clipboard.")
                }
                Toggle(isOn: $host.allowResolutionChange) {
                    Text("Allow devices to change the resolution")
                }
                Toggle(isOn: $host.allowPrivacyScreen) {
                    SettingLabel("Allow devices to hide this Mac's screen", detail: "The device in control can cover this screen with frosted glass or a dark curtain, so people nearby can't watch. The cover names the device and how to stop it. Sessions that hid the screen say so in Devices.")
                }
                // For the person at this Mac: the device in control can't switch it on.
                Toggle(isOn: Binding(get: { host.privacyInputLock }, set: { on in
                    guard !InjectedInputGuard.currentEventIsInjected else { return NSSound.beep() }
                    host.privacyInputLock = on
                })) {
                    SettingLabel("Block keyboard and mouse while hidden", detail: host.hotkeyProblem == nil
                                    ? "Only the device in control can use this Mac while its screen is hidden. \(GlobalHotkey.displayString) still ends the session. Password fields can't be blocked."
                                    : "Needs the emergency stop shortcut, which is unavailable.")
                }
                .disabled(!host.allowPrivacyScreen || host.hotkeyProblem != nil)
                // For the person at this Mac: the device in control can't switch it.
                Toggle(isOn: Binding(get: { host.leaveAfterSession }, set: { on in
                    guard !InjectedInputGuard.currentEventIsInjected else { return NSSound.beep() }
                    host.leaveAfterSession = on
                })) {
                    SettingLabel("Let devices leave this Mac unlocked after a session", detail: "The device in control chooses what happens when its session ends: put this Mac back as it was (locked again if it was locked, display off again if it was off), lock it, lock it and turn the display off, or leave it as it is. Off: this Mac is never left as it is; it's put back as it was instead. Nothing happens when someone used this Mac's own keyboard or mouse meanwhile.")
                }
                // For the person at this Mac: the device in control can't switch it off.
                Toggle(isOn: Binding(get: { host.notifyOnConnect }, set: { on in
                    guard !InjectedInputGuard.currentEventIsInjected else { return NSSound.beep() }
                    host.notifyOnConnect = on
                })) {
                    Text("Notify when a device connects")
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
    @State private var selected: String?

    private static let rowHeight: CGFloat = 40

    var body: some View {
        Form {
            // Like Login Items: a list to select from, with + and − under it.
            Section {
                VStack(spacing: 0) {
                    if host.clients.isEmpty {
                        Text("No devices can control this Mac yet.")
                            .font(.callout).foregroundStyle(Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
                    } else {
                        List(selection: $selected) {
                            ForEach(host.clients) { c in
                                DeviceRow(name: c.name, symbol: Self.symbol(c), detail: detail(c))
                                    .tag(c.id)
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .scrollDisabled(true)
                        .frame(height: CGFloat(host.clients.count) * Self.rowHeight)
                        .contextMenu(forSelectionType: String.self) { ids in
                            if let c = client(ids.first) { Button("Revoke \(c.name)…") { atThisMac { revoking = c } } }
                        }
                        .onDeleteCommand { atThisMac { revoking = client(selected) } }
                    }
                    Divider()
                    HStack(spacing: 2) {
                        Button { atThisMac { openWindow(id: "pair"); NSApp.activate() } } label: {
                            Image(systemName: "plus").frame(width: 24, height: 22).contentShape(Rectangle())
                        }
                        .help("Pair New Device…").accessibilityLabel("Pair New Device…")
                        Divider().frame(height: 16)
                        Button { atThisMac { revoking = client(selected) } } label: {
                            Image(systemName: "minus").frame(width: 24, height: 22).contentShape(Rectangle())
                        }
                        .help("Revoke…").accessibilityLabel("Revoke…")
                        .disabled(client(selected) == nil)
                        Spacer()
                    }
                    .font(.body.weight(.medium))
                    .buttonStyle(.borderless)
                    .padding(.top, 6)
                }
            } header: {
                Text("Devices that can control this Mac")
            }

            Section {
                if host.recentSessions.isEmpty {
                    Text("No device has connected yet.").font(.callout).foregroundStyle(Color.secondary)
                } else {
                    ForEach(host.recentSessions.prefix(Self.sessionsShown)) { s in
                        LabeledContent {
                            Text(s.start.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline).foregroundStyle(Color.secondary).monospacedDigit()
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.deviceName).lineLimit(1).truncationMode(.middle)
                                Text(s.detail(live: s.id == host.liveSessionRecord)).font(.subheadline).foregroundStyle(Color.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                Text("Recent Sessions")
            } footer: {
                footer("Kept on this Mac only.")
            }

            Section {
                LabeledContent("Macs you can control") {
                    HStack(spacing: 10) {
                        Text("\(directory.hosts.count)").foregroundStyle(Color.secondary).monospacedDigit()
                        Button("Your Macs…") { openWindow(id: "macs"); NSApp.activate() }
                    }
                }
            }

            IdentitySection()
        }
        .formStyle(.grouped)
        .settingsTab()
        .alert(revoking.map { "Revoke \($0.name)?" } ?? "", isPresented: present($revoking), presenting: revoking) { peer in
            Button("Cancel", role: .cancel) {}
            Button("Revoke", role: .destructive) { atThisMac { host.revoke(peer); selected = nil } }
        } message: { _ in
            Text("It will be disconnected now and can't control this Mac until you pair it again.")
        }
    }

    /// Pairing and revoking are for the person at this Mac: a click or key injected for
    /// the device in control does nothing here (S2).
    private func atThisMac(_ action: () -> Void) {
        guard !InjectedInputGuard.currentEventIsInjected else { return NSSound.beep() }
        action()
    }

    /// How many of the newest sessions the list shows (the file keeps more).
    private static let sessionsShown = 5

    /// "Paired 3 Dec 2026 · Last connected yesterday".
    private func detail(_ c: TrustedPeer) -> String {
        let paired = "Paired \(c.pairedAt.formatted(date: .abbreviated, time: .omitted))"
        guard let last = host.lastConnected(c) else { return paired }
        return "\(paired) · Last connected \(last.formatted(.relative(presentation: .named)))"
    }

    private func client(_ id: String?) -> TrustedPeer? {
        host.clients.first { $0.id == id }
    }

    private static func symbol(_ c: TrustedPeer) -> String {
        guard c.platform == FHPlatform.ios.rawValue else { return MacKind.symbol(name: c.name) }
        return c.name.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone"
    }

    private func present(_ item: Binding<TrustedPeer?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

private struct DeviceRow: View {
    let name: String
    let symbol: String
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.secondary).frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.subheadline).foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 8)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Remote Control (this Mac controlling another)

private struct RemoteControlSettings: View {
    @AppStorage("client.swapCtrlCmd") private var swapCtrlCmd = false
    @AppStorage("client.passSystemShortcuts") private var passSystemShortcuts = false
    @AppStorage("client.forceRelay") private var forceRelay = false
    @AppStorage(ClipboardSharing.preferenceKey) private var shareClipboard = true
    @AppStorage(HEVCSupport.preferenceKey) private var useHEVC = HEVCSupport.defaultEnabled
    @AppStorage(SnapshotStore.preferenceKey) private var showPreviews = true
    @AppStorage(MacPreferences.globalAfterSessionKey) private var afterSession = 0
    @EnvironmentObject var directory: ClientDirectory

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
                Toggle(isOn: $shareClipboard) {
                    SettingLabel("Share clipboard", detail: "Copy on either Mac, paste on the other. Applies from the next connection.")
                }
            } header: {
                Text("Clipboard")
            }

            Section {
                Picker(selection: $afterSession) {
                    ForEach(MacPreferences.afterSessionChoices, id: \.self) { Text(MacPreferences.title($0)).tag($0.rawValue) }
                } label: {
                    SettingLabel("When a session ends, the other Mac", detail: "“Put It Back as It Was” locks it again if you found it locked, and turns its display off again if it was off. Its owner may refuse “Leave It as It Is”. Nothing happens when someone used that Mac's own keyboard or mouse meanwhile.")
                }
            } header: {
                Text("After a Session")
            }

            Section {
                Toggle(isOn: $showPreviews) {
                    SettingLabel("Show previews of your Macs", detail: "A small, blurred picture of each Mac's screen from your last session. Turning this off deletes them.")
                }
            } header: {
                Text("Your Macs")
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
        .onChange(of: showPreviews) { _, on in
            SnapshotStore.setEnabled(on)
            directory.reloadSnapshots()
        }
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
