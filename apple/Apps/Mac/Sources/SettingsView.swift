import AppKit
import FarhandClient
import FarhandCore
import FarhandHost
import SwiftUI

/// Farhand ▸ Settings… (⌘,): a standard tabbed macOS settings window. One size for
/// every tab, so the window doesn't jump when you switch; a longer tab scrolls.
struct SettingsView: View {
    /// Opens on the tab used last, like other Mac apps' settings.
    @AppStorage("settings.tab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            SharingSettings()
                .tabItem { Label("Sharing", systemImage: "rectangle.inset.filled.and.person.filled") }.tag("sharing")
            DevicesSettings()
                .tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }.tag("devices")
            RemoteControlSettings()
                .tabItem { Label("Controlling", systemImage: "keyboard") }.tag("remote")
            PrivacySettings()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }.tag("privacy")
        }
        .frame(width: 540, height: 500)
    }
}

// MARK: General (this Mac)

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
                Toggle("Keep awake while sharing", isOn: $host.keepAwake)
                Toggle("Router port mapping", isOn: $host.allowRouterMapping)
                LabeledContent("Emergency stop") {
                    Text(host.hotkeyProblem == nil ? GlobalHotkey.displayString : "Unavailable")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(host.hotkeyProblem == nil ? Color.secondary : Color.orange)
                }
                .help(host.hotkeyProblem.map { "Unavailable: \($0). Use End Session in the menu." } ?? "Ends the session and pauses sharing.")
            }

            UpdatesSection()
        }
        .formStyle(.grouped)
    }
}

// MARK: Sharing (what devices controlling this Mac may do)

private struct SharingSettings: View {
    @EnvironmentObject var host: HostController

    var body: some View {
        Form {
            Section {
                Toggle("Open a terminal", isOn: $host.allowTerminal)
                Toggle("Send and receive files", isOn: $host.allowFileTransfer)
                Toggle("Use the clipboard", isOn: $host.shareClipboard)
                Toggle("Change the resolution", isOn: $host.allowResolutionChange)
                Toggle("Hide the screen", isOn: $host.allowPrivacyScreen)
                // The owner's switches: the device in control can't flip them.
                Toggle("Leave it unlocked after a session", isOn: atThisMac($host.leaveAfterSession))
            } header: {
                Text("Devices can")
            }

            Section {
                Toggle(isOn: atThisMac($host.privacyInputLock)) {
                    Text("Block keyboard and mouse while hidden")
                    if host.hotkeyProblem != nil { Text("Needs the emergency stop shortcut.") }
                }
                .disabled(!host.allowPrivacyScreen || host.hotkeyProblem != nil)
                Toggle("Notify when a device connects", isOn: atThisMac($host.notifyOnConnect))
            }
        }
        .formStyle(.grouped)
    }

    /// Changes only from this Mac's own keyboard and mouse, never from the device in control.
    private func atThisMac(_ b: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { b.wrappedValue }, set: { on in
            guard !InjectedInputGuard.currentEventIsInjected else { return NSSound.beep() }
            b.wrappedValue = on
        })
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
                Toggle("Share clipboard", isOn: $shareClipboard)
                Picker("After a session", selection: $afterSession) {
                    ForEach(MacPreferences.afterSessionChoices, id: \.self) { Text(MacPreferences.title($0)).tag($0.rawValue) }
                }
                Toggle("Mac previews", isOn: $showPreviews)
            }

            Section {
                Toggle("Relay only", isOn: $forceRelay)
                Toggle("HEVC video", isOn: $useHEVC)
            } header: {
                Text("Advanced")
            }
        }
        .formStyle(.grouped)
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
                footer("Anonymous. Never your screen or what you type.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Updates and identity (in General and Devices)

private struct UpdatesSection: View {
    private let updater = AppServices.shared.updater
    @State private var autoInstall = AppServices.shared.updater.automaticallyInstalls

    var body: some View {
        Section {
            LabeledContent("Version", value: Self.version)
            Toggle("Install automatically", isOn: Binding(get: { autoInstall }, set: { on in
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
        return info?["CFBundleShortVersionString"] as? String ?? "?"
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
        }
    }
}

// MARK: building blocks

private func footer(_ text: String) -> some View {
    Text(text).font(.subheadline).foregroundStyle(Color.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
}
