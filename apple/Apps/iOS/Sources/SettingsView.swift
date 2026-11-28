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
    @AppStorage(HEVCSupport.preferenceKey) private var useHEVC = true
    @State private var usageData = Telemetry.isEnabled
    @State private var confirmUsageOff = false
    @State private var forgetting: TrustedPeer?

    var body: some View {
        NavigationStack {
            Form {
                keyboard
                pairedMacs
                privacy
                advanced
                about
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .onChange(of: swapCtrlCmd) { _, on in if on { Telemetry.feature(.ctrlCmdSwapOn) } }
            .onChange(of: forceRelay) { _, on in if on { Telemetry.feature(.alwaysRelayOn) } }
            .alert("Turn off usage data?", isPresented: $confirmUsageOff) {
                Button("Keep Sharing", role: .cancel) {}
                Button("Turn Off", role: .destructive) {
                    usageData = false
                    Telemetry.setEnabled(false)
                }
            } message: {
                Text("Farhand uses anonymous usage, quality and crash data to fix problems and improve connections. Security logging continues either way.")
            }
            .confirmationDialog(
                forgetting.map { "Forget \($0.name)?" } ?? "",
                isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                titleVisibility: .visible,
                presenting: forgetting
            ) { peer in
                Button("Forget Mac", role: .destructive) { directory.forget(peer) }
            } message: { _ in
                Text("You'll need to scan a new pairing code on that Mac to connect again.")
            }
        }
        .presentationBackground(Theme.background)
    }

    // MARK: sections

    private var keyboard: some View {
        Section {
            Toggle(isOn: $swapCtrlCmd) {
                SettingLabel("Use Ctrl as ⌘", symbol: "command", color: .indigo,
                             detail: "For PC keyboards: Ctrl+C on your keyboard sends ⌘C to the Mac.")
            }
            .accessibilityIdentifier("setting-swap-ctrl-cmd")
        } header: {
            Text("Hardware Keyboard")
        } footer: {
            Text("Only affects a keyboard connected to this \(deviceKind). Applies the next time you connect.")
        }
    }

    private var pairedMacs: some View {
        Section {
            if directory.hosts.isEmpty {
                Text("No Macs paired yet. Tap the scan button on the home screen to pair one.")
                    .font(Theme.body(14)).foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(directory.hosts) { row in
                    HStack(spacing: 12) {
                        SettingIcon(symbol: "desktopcomputer", color: row.online == true ? Theme.accent : .gray)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.peer.name).lineLimit(1)
                            Text(macDetail(row)).font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer(minLength: 8)
                        Button("Forget") { forgetting = row.peer }
                            .font(Theme.body(14))
                            .foregroundStyle(Theme.danger)
                            .buttonStyle(.borderless)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: "Forget") { forgetting = row.peer }
                }
            }
        } header: {
            Text("Paired Macs")
        }
    }

    private var privacy: some View {
        Section {
            Toggle(isOn: Binding(get: { usageData }, set: { on in
                if on {
                    usageData = true
                    Telemetry.setEnabled(true)
                } else {
                    confirmUsageOff = true
                }
            })) {
                SettingLabel("Share usage data", symbol: "chart.bar.fill", color: .blue,
                             detail: "Anonymous usage, quality and crash data.")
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
            Text("Usage data never includes your screen, keystrokes, clipboard or terminal.")
        }
    }

    private var advanced: some View {
        Section {
            Toggle(isOn: $forceRelay) {
                SettingLabel("Always use relay server", symbol: "arrow.triangle.branch", color: .orange,
                             detail: "Slower. Only for troubleshooting connections.")
            }
            .accessibilityIdentifier("setting-force-relay")
            if HEVCSupport.decoderAvailable {
                Toggle(isOn: $useHEVC) {
                    SettingLabel("Use HEVC video", symbol: "textformat.size", color: .teal,
                                 detail: "Sharper text at the same bandwidth. Turn off only if the picture misbehaves; H.264 is used instead.")
                }
            }
        } header: {
            Text("Advanced")
        } footer: {
            Text("Normally your \(deviceKind) connects straight to your Mac and uses the encrypted relay only when it has to. Settings here apply the next time you connect.")
        }
    }

    private var about: some View {
        Section {
            LabeledContent("Version", value: Self.version)
            LabeledContent("Device name", value: directory.deviceName)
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
        } header: {
            Text("About")
        } footer: {
            Text("The ID is shown on your Mac while pairing, so you can check you're pairing the right device.")
        }
    }

    // MARK: helpers

    private var deviceKind: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    private func macDetail(_ row: ClientDirectory.HostRow) -> String {
        let paired = "Paired \(row.peer.pairedAt.formatted(date: .abbreviated, time: .omitted))"
        switch row.online {
        case true?: return "Online · \(paired)"
        case false?: return "Offline · \(paired)"
        case nil: return paired
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}

/// Settings-style row label: a tinted rounded icon, a title and an optional explanation.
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
        HStack(spacing: 12) {
            SettingIcon(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.textPrimary)
                if let detail {
                    Text(detail).font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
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
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}
