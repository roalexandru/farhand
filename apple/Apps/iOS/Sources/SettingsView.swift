import FarhandClient
import FarhandCore
import SwiftUI
import UIKit

/// The Settings sheet opened from the gear on the home screen.
struct SettingsView: View {
    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.dismiss) private var dismiss
    @AppStorage("swapCtrlCmd") private var swapCtrlCmd = false
    @AppStorage("forceRelay") private var forceRelay = false
    @AppStorage(ClipboardSharing.preferenceKey) private var shareClipboard = true
    @AppStorage(HEVCSupport.preferenceKey) private var useHEVC = HEVCSupport.defaultEnabled
    @State private var usageData = Telemetry.isEnabled
    @AppStorage(SnapshotStore.preferenceKey) private var showPreviews = true
    @AppStorage(ConnectGate.preferenceKey) private var requireAuth = false
    /// "Face ID", "Touch ID", "Passcode"; nil if this device has no passcode.
    @State private var authMethod = ConnectGate.method
    @State private var forgetting: TrustedPeer?

    var body: some View {
        NavigationStack {
            Form {
                keyboard
                clipboard
                pairedMacs
                security
                privacy
                advanced
                about
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .onChange(of: swapCtrlCmd) { _, on in if on { Telemetry.feature(.ctrlCmdSwapOn) } }
            .onChange(of: forceRelay) { _, on in if on { Telemetry.feature(.alwaysRelayOn) } }
            .confirmationDialog(
                forgetting.map { "Forget \($0.name)?" } ?? "",
                isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                titleVisibility: .visible,
                presenting: forgetting
            ) { peer in
                Button("Forget Mac", role: .destructive) { directory.forget(peer) }
            } message: { _ in
                Text("To connect again, pair it again.")
            }
        }
    }

    // MARK: sections

    private var keyboard: some View {
        Section {
            Toggle(isOn: $swapCtrlCmd) {
                SettingLabel("Use Ctrl as ⌘", symbol: "command", color: .indigo)
            }
            .accessibilityIdentifier("setting-swap-ctrl-cmd")
        } header: {
            Text("Hardware Keyboard")
        } footer: {
            Text("For PC keyboards: Ctrl+C sends ⌘C.")
        }
    }

    private var clipboard: some View {
        Section {
            Toggle(isOn: $shareClipboard) {
                SettingLabel("Share Clipboard", symbol: "doc.on.clipboard", color: .teal)
            }
            .accessibilityIdentifier("setting-share-clipboard")
        } header: {
            Text("Clipboard")
        } footer: {
            Text("Text you copy on the Mac during a session is ready to paste on this iPhone. To send text to the Mac, tap the paste key above the keyboard; touch and hold it to put the text on the Mac's clipboard instead.")
        }
    }

    private var pairedMacs: some View {
        Section {
            if directory.hosts.isEmpty {
                Text("None").foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(directory.hosts) { row in
                    LabeledContent {
                        Text(macStatus(row))
                    } label: {
                        SettingLabel(row.peer.name, symbol: "desktopcomputer", color: row.online == true ? Theme.accent : .gray)
                    }
                    .swipeActions {
                        Button("Forget", role: .destructive) { forgetting = row.peer }
                    }
                    .contextMenu {
                        Button("Forget", systemImage: "trash", role: .destructive) { forgetting = row.peer }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: "Forget") { forgetting = row.peer }
                }
            }
        } header: {
            Text("Paired Macs")
        }
    }

    private var security: some View {
        Section {
            // Both directions ask first: switching it off without the owner would defeat it.
            Toggle(isOn: Binding(get: { requireAuth }, set: { on in
                Task {
                    let reason = on ? "Turn on \(ConnectGate.title(method: authMethod))" : "Turn off \(ConnectGate.title(method: authMethod))"
                    if await ConnectGate.authenticate(reason: reason) { requireAuth = on }
                }
            })) {
                SettingLabel(ConnectGate.title(method: authMethod), symbol: authSymbol, color: .green)
            }
            .disabled(authMethod == nil && !requireAuth)
            .accessibilityIdentifier("setting-require-auth")
            Toggle(isOn: $showPreviews) {
                SettingLabel("Show Previews of Your Macs", symbol: "photo", color: .purple)
            }
            .accessibilityIdentifier("setting-show-previews")
        } header: {
            Text("Security")
        } footer: {
            Text(authMethod == nil
                 ? "Set a passcode on this \(deviceKind) to require it before connecting. Previews are small, blurred pictures of each Mac's screen from your last session; turning them off deletes them."
                 : "Asks before a session starts from this screen. Previews are small, blurred pictures of each Mac's screen from your last session; turning them off deletes them.")
        }
        .onChange(of: showPreviews) { _, on in
            SnapshotStore.setEnabled(on)
            directory.reloadSnapshots()
        }
    }

    private var authSymbol: String {
        switch authMethod {
        case "Face ID": "faceid"
        case "Touch ID": "touchid"
        case "Optic ID": "opticid"
        default: "lock.fill"
        }
    }

    private var privacy: some View {
        Section {
            Toggle(isOn: Binding(get: { usageData }, set: { on in
                usageData = on
                Telemetry.setEnabled(on)
            })) {
                SettingLabel("Share Usage Data", symbol: "chart.bar.fill", color: .blue)
            }
            Link(destination: AppTelemetry.privacyURL) {
                HStack {
                    SettingLabel("Privacy Policy", symbol: "hand.raised.fill", color: .blue)
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                }
            }
            .foregroundStyle(Theme.textPrimary)
        } header: {
            Text("Privacy")
        } footer: {
            // Only while sharing is on: nothing to explain once it's off.
            if usageData {
                Text("Farhand shares anonymous usage and crash data, never your screen, keystrokes, clipboard or terminal.")
            }
        }
    }

    private var advanced: some View {
        Section {
            Toggle(isOn: $forceRelay) {
                SettingLabel("Always Use Relay", symbol: "arrow.triangle.branch", color: .orange)
            }
            .accessibilityIdentifier("setting-force-relay")
            if HEVCSupport.decoderAvailable {
                Toggle(isOn: $useHEVC) {
                    SettingLabel("Use HEVC Video", symbol: "textformat.size", color: .teal)
                }
            }
        } header: {
            Text("Advanced")
        } footer: {
            Text("Applies the next time you connect.")
        }
    }

    private var about: some View {
        Section {
            LabeledContent("Version", value: Self.version)
            LabeledContent("Device Name", value: directory.deviceName)
            LabeledContent("This \(deviceKind)'s ID") {
                Text(directory.ownFingerprint).font(Theme.mono(13)).textSelection(.enabled)
            }
            Link(destination: URL(string: "https://farhand.pmnotes.ai")!) {
                HStack {
                    Text("Website")
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.textTertiary)
                }
            }
            .foregroundStyle(Theme.textPrimary)
            NavigationLink("Third-Party Notices") { ThirdPartyNotices() }
                .foregroundStyle(Theme.textPrimary)
        } header: {
            Text("About")
        }
    }

    // MARK: helpers

    private var deviceKind: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    private func macStatus(_ row: ClientDirectory.HostRow) -> String {
        if row.unpaired { return ClientDirectory.HostRow.unpairedLabel }
        switch row.online {
        case true?: return "Online"
        case false?: return "Offline"
        case nil: return ""
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}

/// The licenses of the software Farhand includes (ThirdPartyNotices.txt in the app bundle).
private struct ThirdPartyNotices: View {
    private static let text = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "The notices file is missing from this build."

    var body: some View {
        ScrollView {
            Text(Self.text)
                .font(.caption.monospaced())
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Third-Party Notices")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings-style row label: a tinted rounded icon and a one-line title.
private struct SettingLabel: View {
    let title: String
    let symbol: String
    let color: Color

    init(_ title: String, symbol: String, color: Color) {
        self.title = title
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        HStack(spacing: 12) {
            SettingIcon(symbol: symbol, color: color)
            Text(title).foregroundStyle(Theme.textPrimary).lineLimit(1)
        }
    }
}

private struct SettingIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}
