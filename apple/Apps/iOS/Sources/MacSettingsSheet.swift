import FarhandClient
import FarhandCore
import SwiftUI

/// One paired Mac's settings on this device, from Edit… in the ⋯ menu on its card: its name here,
/// how sessions with it start (quality, resolution, privacy screen), the saved unlock
/// password, what the Mac does when a session ends (its owner may refuse "leave it"),
/// and Forget.
struct MacSettingsSheet: View {
    let row: ClientDirectory.HostRow
    @EnvironmentObject var directory: ClientDirectory
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var quality: FHQualityPreset
    @State private var resolution: ResolutionChoice
    @State private var privacy: FHPrivacyScreen
    @State private var passwordSaved: Bool
    @State private var tapTerminal: Bool
    @State private var onDisconnect: DisconnectBehavior
    @State private var afterSession: FHAfterSession
    @State private var options: [MacPreferences.Option: Bool]
    @AppStorage(ClipboardSharing.preferenceKey) private var globalClipboard = true
    @AppStorage("swapCtrlCmd") private var globalSwap = false
    @AppStorage("forceRelay") private var globalRelay = false
    @AppStorage(ConnectGate.preferenceKey) private var globalAuth = false
    @State private var confirmForget = false
    @FocusState private var nameFocused: Bool

    init(row: ClientDirectory.HostRow) {
        self.row = row
        let id = row.peer.deviceID
        _name = State(initialValue: MacPreferences.name(hostID: id) ?? "")
        _quality = State(initialValue: MacPreferences.quality(hostID: id))
        _resolution = State(initialValue: ResolutionChoice.load(hostID: id))
        _privacy = State(initialValue: PrivacyChoice.load(hostID: id))
        _passwordSaved = State(initialValue: SavedMacPasswords.isSaved(hostID: id))
        _tapTerminal = State(initialValue: MacPreferences.tapOpensTerminal(hostID: id))
        _onDisconnect = State(initialValue: MacPreferences.onDisconnect(hostID: id))
        _afterSession = State(initialValue: MacPreferences.afterSession(hostID: id))
        var o: [MacPreferences.Option: Bool] = [:]
        for k in MacPreferences.Option.allCases { o[k] = MacPreferences.option(k, hostID: id) }
        _options = State(initialValue: o)
    }

    private var hostID: String { row.peer.deviceID }

    private var afterSessionFooter: String {
        var t = "“Put It Back as It Was” locks the Mac again if you found it locked, and turns its display off again if it was off. Nothing happens on the Mac when someone used its own keyboard or mouse meanwhile. Reconnecting automatically tries three times; a session ended on purpose never reconnects by itself."
        switch MacPreferences.hostSupport(hostID: hostID) {
        case .unsupported: t += " This Mac's Farhand is older: until it's updated, it follows its own setting."
        case .noLeave: t += " This Mac's owner doesn't let devices leave it unlocked, so “Leave It as It Is” puts it back as it was."
        default: break
        }
        return t
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(row.macName, text: $name)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .autocorrectionDisabled()
                        .onSubmit(saveName)
                        .accessibilityIdentifier("mac-name")
                } header: {
                    Text("Name")
                } footer: {
                    Text("Only on this \(deviceWord). The Mac calls itself “\(row.macName)”.")
                }

                Section {
                    Picker("Tapping the Card", selection: $tapTerminal) {
                        Text("Shows the Screen").tag(false)
                        Text("Opens Terminal").tag(true)
                    }
                } header: {
                    Text("Connecting")
                }

                Section {
                    Picker("The Mac", selection: $afterSession) {
                        ForEach(MacPreferences.afterSessionChoices, id: \.self) { Text(MacPreferences.title($0)).tag($0) }
                    }
                    .accessibilityIdentifier("mac-after-session")
                    Picker("If the Connection Drops", selection: $onDisconnect) {
                        ForEach(DisconnectBehavior.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("When a Session Ends")
                } footer: {
                    Text(afterSessionFooter)
                }

                Section {
                    optionPicker(.shareClipboard, "Share Clipboard", global: globalClipboard)
                    optionPicker(.swapCtrlCmd, "Use Ctrl as ⌘", global: globalSwap)
                    optionPicker(.forceRelay, "Always Use Relay", global: globalRelay)
                    optionPicker(.requireAuth, ConnectGate.title(method: ConnectGate.method), global: globalAuth)
                } header: {
                    Text("This Mac Only")
                } footer: {
                    Text("“Same as Settings” follows the setting in Farhand's Settings. Changing \(ConnectGate.method ?? "the passcode") here asks first.")
                }

                Section {
                    Picker("Quality", selection: $quality) {
                        ForEach(MacPreferences.qualities, id: \.self) { Text(MacPreferences.title($0)).tag($0) }
                    }
                    Picker("Resolution", selection: $resolution) {
                        Text("The Mac's Own").tag(ResolutionChoice.host)
                        Text("Fit This Screen").tag(ResolutionChoice.fit)
                        if case let .mode(w, h, _) = resolution {
                            Text("\(w) × \(h)").tag(resolution)
                        }
                    }
                    Picker("Hide Mac's Screen", selection: $privacy) {
                        ForEach(PrivacyChoice.menuModes, id: \.self) { Text(PrivacyChoice.title($0)).tag($0) }
                    }
                } header: {
                    Text("Sessions")
                } footer: {
                    Text("Used each time you connect, and changed when you pick another in a session. Resolution and hiding the screen work only if the Mac allows them; the Mac goes back to its own resolution when the session ends.")
                }

                Section {
                    if passwordSaved {
                        LabeledContent("Mac password", value: "Saved")
                        Button("Forget Saved Password", role: .destructive) {
                            SavedMacPasswords.delete(hostID: hostID)
                            passwordSaved = false
                        }
                    } else {
                        LabeledContent("Mac password", value: "Not saved")
                    }
                } header: {
                    Text("Unlock")
                } footer: {
                    Text("When the Mac is locked, Unlock in a session types its password. Tick “Save on This \(deviceWord)” there to keep it, protected by \(SavedMacPasswords.biometryName ?? "your passcode").")
                }

                Section {
                    LabeledContent("Device ID", value: PendingPairing.fingerprint(deviceID: hostID))
                        .font(.system(.body, design: .monospaced))
                    LabeledContent("Paired", value: row.peer.pairedAt.formatted(date: .abbreviated, time: .omitted))
                    Button("Forget This Mac", role: .destructive) { confirmForget = true }
                        .accessibilityIdentifier("forget-mac")
                }
            }
            .navigationTitle(row.peer.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { saveName(); dismiss() }.fontWeight(.semibold)
                }
            }
            .onChange(of: nameFocused) { _, focused in if !focused { saveName() } }
            .onChange(of: quality) { _, q in MacPreferences.setQuality(q, hostID: hostID) }
            .onChange(of: tapTerminal) { _, t in MacPreferences.setTapOpensTerminal(t, hostID: hostID) }
            .onChange(of: onDisconnect) { _, b in MacPreferences.setOnDisconnect(b, hostID: hostID) }
            .onChange(of: afterSession) { _, c in MacPreferences.setAfterSession(c, hostID: hostID) }
            .onChange(of: resolution) { _, r in r.save(hostID: hostID) }
            .onChange(of: privacy) { _, p in PrivacyChoice.save(p, hostID: hostID) }
            .confirmationDialog("Forget \(row.peer.name)?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget Mac", role: .destructive) {
                    directory.forget(row.peer)
                    dismiss()
                }
            } message: {
                Text("To connect again, pair it again.")
            }
        }
    }

    /// "Same as Settings (On/Off)", On, Off. Face ID / passcode changes ask first.
    private func optionPicker(_ o: MacPreferences.Option, _ title: String, global: Bool) -> some View {
        Picker(title, selection: Binding(get: { options[o] }, set: { new in setOption(o, new) })) {
            Text("Same as Settings (\(global ? "On" : "Off"))").tag(Bool?.none)
            Text("On").tag(Bool?.some(true))
            Text("Off").tag(Bool?.some(false))
        }
    }

    private func setOption(_ o: MacPreferences.Option, _ value: Bool?) {
        guard o == .requireAuth else {
            options[o] = value
            MacPreferences.setOption(o, value, hostID: hostID)
            return
        }
        // Like the global switch: either direction asks the owner first.
        Task {
            guard await ConnectGate.authenticate(reason: "Change \(ConnectGate.title(method: ConnectGate.method)) for \(row.peer.name)") else { return }
            options[o] = value
            MacPreferences.setOption(o, value, hostID: hostID)
        }
    }

    private var deviceWord: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    private func saveName() {
        directory.rename(row, to: name)
    }
}
