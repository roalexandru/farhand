import FarhandClient
import SwiftUI

/// What the focused terminal window can do, for the menu bar commands.
struct TerminalActions {
    var bigger: () -> Void
    var smaller: () -> Void
    var defaultSize: () -> Void
    var find: () -> Void
    var findNext: () -> Void
    var findPrevious: () -> Void
    var clear: () -> Void
    var reconnect: () -> Void
}

/// What the focused remote window can do, for the menu bar commands.
struct RemoteActions {
    var fit: () -> Void
    var actualSize: () -> Void
    var isFit: Bool
    var toggleStats: () -> Void
    var showsStats: Bool
    var reconnect: () -> Void
    var openTerminal: () -> Void
    var sendFiles: (() -> Void)?
}

private struct TerminalActionsKey: FocusedValueKey { typealias Value = TerminalActions }
private struct RemoteActionsKey: FocusedValueKey { typealias Value = RemoteActions }

extension FocusedValues {
    var terminalActions: TerminalActions? {
        get { self[TerminalActionsKey.self] }
        set { self[TerminalActionsKey.self] = newValue }
    }

    var remoteActions: RemoteActions? {
        get { self[RemoteActionsKey.self] }
        set { self[RemoteActionsKey.self] = newValue }
    }
}

extension Notification.Name {
    /// Puts the Your Macs window's Add Mac tile into its link field.
    static let farhandAddMac = Notification.Name("farhand.addMac")
}

/// The main menu while a Farhand window is open (the app is in the Dock then): every
/// action and shortcut is listed here, as in first-party apps.
struct FarhandCommands: Commands {
    @FocusedValue(\.terminalActions) private var terminal
    @FocusedValue(\.remoteActions) private var remote
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { AppServices.shared.updater.checkForUpdates() }
        }

        CommandGroup(replacing: .newItem) {
            Button("Add Mac…") {
                openWindow(id: "macs")
                // Let the window appear before its tile listens.
                DispatchQueue.main.async { NotificationCenter.default.post(name: .farhandAddMac, object: nil) }
            }
            .keyboardShortcut("n")
            Button("Pair New Device…") { openWindow(id: "pair") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            if let send = remote?.sendFiles {
                Divider()
                Button("Send Files…", action: send)
            }
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find…") { terminal?.find() }.keyboardShortcut("f").disabled(terminal == nil)
            Button("Find Next") { terminal?.findNext() }.keyboardShortcut("g").disabled(terminal == nil)
            Button("Find Previous") { terminal?.findPrevious() }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(terminal == nil)
            Divider()
            Button("Clear to Start") { terminal?.clear() }.keyboardShortcut("k").disabled(terminal == nil)
        }

        CommandGroup(before: .toolbar) {
            if let remote {
                Toggle("Fit to Window", isOn: Binding(get: { remote.isFit }, set: { if $0 { remote.fit() } }))
                    .keyboardShortcut("1")
                Toggle("Actual Size", isOn: Binding(get: { !remote.isFit }, set: { if $0 { remote.actualSize() } }))
                    .keyboardShortcut("2")
                Toggle("Show Stats", isOn: Binding(get: { remote.showsStats }, set: { _ in remote.toggleStats() }))
                Divider()
            }
            if let terminal {
                Button("Bigger", action: terminal.bigger).keyboardShortcut("+")
                Button("Smaller", action: terminal.smaller).keyboardShortcut("-")
                Button("Default Size", action: terminal.defaultSize).keyboardShortcut("0", modifiers: [.command, .option])
                Divider()
            }
        }

        CommandMenu("Connection") {
            Button("Reconnect") { remote?.reconnect() ?? terminal?.reconnect() }
                .keyboardShortcut("r")
                .disabled(remote == nil && terminal == nil)
            Button("Open Terminal") { remote?.openTerminal() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(remote == nil)
        }

        CommandGroup(before: .windowList) {
            Button("Your Macs") { openWindow(id: "macs") }.keyboardShortcut("0")
            Divider()
        }
    }
}
