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

    var body: some View {
        NavigationStack {
            Form {
                keyboard
                clipboard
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
            Text("Ctrl+C sends ⌘C.")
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
                SettingLabel("Require \(authMethod ?? "Passcode")", symbol: authSymbol, color: .green)
            }
            .disabled(authMethod == nil && !requireAuth)
            .accessibilityIdentifier("setting-require-auth")
            Toggle(isOn: $showPreviews) {
                SettingLabel("Mac Previews", symbol: "photo", color: .purple)
            }
            .accessibilityIdentifier("setting-show-previews")
        } header: {
            Text("Security")
        } footer: {
            if authMethod == nil { Text("Needs a passcode on this \(deviceKind).") }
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
                Text("Anonymous. Never your screen or what you type.")
            }
        }
    }

    private var advanced: some View {
        Section {
            Toggle(isOn: $forceRelay) {
                SettingLabel("Relay Only", symbol: "arrow.triangle.branch", color: .orange)
            }
            .accessibilityIdentifier("setting-force-relay")
            if HEVCSupport.decoderAvailable {
                Toggle(isOn: $useHEVC) {
                    SettingLabel("HEVC Video", symbol: "textformat.size", color: .teal)
                }
            }
        } header: {
            Text("Advanced")
        }
    }

    private var about: some View {
        Section {
            LabeledContent("Version", value: Self.version)
            LabeledContent("Device Name", value: directory.deviceName)
            LabeledContent("Device ID") {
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
