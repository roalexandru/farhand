import FarhandCore
import SwiftUI

/// The Unlock button's flow, shared by the iPhone and Mac clients. With a saved password
/// it asks for Face ID / Touch ID and types it; otherwise it asks for the password. A
/// password is only saved (when the user ticked Save) once the Mac has actually unlocked,
/// so a typo is never kept. Passwords stay in memory only while needed and are never logged.
@MainActor
public final class UnlockController: ObservableObject {
    @Published public var prompting = false
    @Published public var password = ""
    @Published public var save = false
    @Published public private(set) var message: String?
    @Published public private(set) var isSaved: Bool
    @Published public private(set) var busy = false
    /// Owned by the model (`RemoteSessionModel.unlocker`).
    private unowned let model: RemoteSessionModel
    private var watch: Task<Void, Never>?

    public init(model: RemoteSessionModel) {
        self.model = model
        isSaved = SavedMacPasswords.isSaved(hostID: model.host.deviceID)
    }

    public var hostName: String { model.host.name }

    public var saveTitle: String { "Save on This \(Self.deviceKind)" }

    public var canSave: Bool { SavedMacPasswords.canSave }

    public var saveFooter: String {
        guard canSave else { return "Set a passcode on this \(Self.deviceKind) to save it." }
        let gate = SavedMacPasswords.biometryName ?? (Self.deviceKind == "Mac" ? "This Mac's password" : "Your passcode")
        return "Kept only in this \(Self.deviceKind)'s Keychain, not synced. \(gate) is needed each time it's used."
    }

    /// What the button does: types the saved password after Face ID / Touch ID, or asks.
    /// `busy` from the tap until the Mac reports it unlocked (or the 6 s wait ends), so a
    /// second tap can't type the password a second time, into the unlocked Mac.
    public func unlockTapped() {
        guard !busy, model.hostStatus.screenLocked else { return }
        guard isSaved else { return ask(nil) }
        busy = true
        let id = model.host.deviceID, reason = "Unlock \(model.host.name)"
        Task.detached {
            let result = SavedMacPasswords.read(hostID: id, reason: reason)
            await MainActor.run { self.finishRead(result) }
        }
    }

    /// Opens the prompt to type it by hand (also offered when a saved password exists).
    public func ask(_ note: String?) {
        message = note
        password = ""
        save = save || isSaved
        prompting = true
    }

    public func submit() {
        let typed = password
        password = ""
        prompting = false
        guard !typed.isEmpty, !busy else { return }
        // Not sent if the Mac unlocked while the prompt was up.
        guard model.unlock(password: typed) else { return }
        watchUnlock(saving: save ? typed : nil, fromSaved: false)
    }

    public func cancel() {
        password = ""
        prompting = false
    }

    public func forgetSaved() {
        SavedMacPasswords.delete(hostID: model.host.deviceID)
        isSaved = false
        save = false
    }

    /// The Mac reported it's unlocked: nothing left to ask.
    public func macUnlocked() {
        if prompting { cancel() }
    }

    private func finishRead(_ result: SavedMacPasswords.ReadResult) {
        busy = false
        switch result {
        case .password(let p):
            // The Mac may have been unlocked while Face ID was up: then nothing is typed.
            guard model.unlock(password: p) else { return }
            watchUnlock(saving: nil, fromSaved: true)
        case .notSaved:
            isSaved = false
            ask("The saved password can't be used any more (Face ID or Touch ID changed). Type it again.")
        case .cancelled:
            break
        }
    }

    /// Waits up to 6 s for the Mac to report it unlocked. Then saves `saving`, if any; if it
    /// stays locked, asks again (the password was wrong, or the saved one is out of date).
    private func watchUnlock(saving: String?, fromSaved: Bool) {
        watch?.cancel()
        busy = true
        watch = Task { [weak self] in
            defer { if !Task.isCancelled { self?.busy = false } }
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if !self.model.hostStatus.screenLocked {
                    if let saving, SavedMacPasswords.canSave {
                        try? SavedMacPasswords.save(saving, hostID: self.model.host.deviceID)
                        self.isSaved = SavedMacPasswords.isSaved(hostID: self.model.host.deviceID)
                    }
                    return
                }
            }
            guard let self, !Task.isCancelled, self.model.display == .live else { return }
            self.ask(fromSaved ? "Still locked. The saved password may be out of date: type it again to replace it."
                               : "Still locked. Check the password and try again.")
        }
    }

    static var deviceKind: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }
}

/// The password prompt: a secure field, "Save on This iPhone", and Forget when saved.
public struct UnlockPrompt: View {
    @ObservedObject var unlock: UnlockController
    @FocusState private var focused: Bool

    public init(unlock: UnlockController) { self.unlock = unlock }

    public var body: some View {
        #if os(iOS)
        NavigationStack {
            form
                .navigationTitle("Unlock \(unlock.hostName)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { unlock.cancel() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Unlock") { unlock.submit() }.disabled(unlock.password.isEmpty)
                    }
                }
        }
        .presentationDetents([.medium, .large])
        #else
        VStack(alignment: .leading, spacing: 0) {
            Text("Unlock \(unlock.hostName)").font(.headline).padding([.horizontal, .top], 20)
            form.scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { unlock.cancel() }.keyboardShortcut(.cancelAction)
                Button("Unlock") { unlock.submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(unlock.password.isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
        #endif
    }

    private var form: some View {
        Form {
            Section {
                SecureField("Password", text: $unlock.password)
                    .focused($focused)
                    .onSubmit { unlock.submit() }
                    #if os(iOS)
                    // No .textContentType(.password): it makes iOS treat this as a sign-in
                    // and offer to save the Mac's password in iCloud Keychain, which syncs.
                    // The only copy Farhand keeps is the device-only one behind "Save".
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    #endif
                    .accessibilityIdentifier("unlock-password")
            } footer: {
                if let m = unlock.message {
                    Text(m).foregroundStyle(Color.red)
                } else {
                    Text("Farhand types it into the Mac's lock screen and presses Return, over the encrypted session.")
                }
            }
            Section {
                Toggle(unlock.saveTitle, isOn: $unlock.save).disabled(!unlock.canSave)
            } footer: {
                Text(unlock.saveFooter)
            }
            if unlock.isSaved {
                Section {
                    Button("Forget Saved Password", role: .destructive) { unlock.forgetSaved() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { focused = true }
    }
}

private struct UnlockSheet: ViewModifier {
    @ObservedObject var unlock: UnlockController
    func body(content: Content) -> some View {
        content.sheet(isPresented: $unlock.prompting, onDismiss: { unlock.cancel() }) { UnlockPrompt(unlock: unlock) }
    }
}

public extension View {
    /// Presents the Unlock password prompt when `unlock` asks for it.
    func unlockSheet(_ unlock: UnlockController) -> some View { modifier(UnlockSheet(unlock: unlock)) }
}
