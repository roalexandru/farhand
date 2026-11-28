import AppKit
import FarhandClient
import FarhandCore
import SwiftTerm
import SwiftUI

/// A shell on another Mac (README §6, Terminal), one window per host: SwiftTerm's
/// native view with Farhand's colours. Mouse selection, ⌘C/⌘V, ⌘F (find) and ⌘A work
/// as in Terminal; ⌘+ / ⌘− / ⌘0 change the text size.
struct TerminalWindow: View {
    @StateObject private var model: TerminalSessionModel
    @AppStorage("mac.terminalFontSize") private var fontSize: Double = MacTerminalTheme.defaultFontSize
    @Environment(\.dismiss) private var dismiss

    init(model: @autoclosure @escaping () -> TerminalSessionModel) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        ZStack {
            Color(nsColor: MacTerminalTheme.color(MacTerminalTheme.background))
            MacTerminalPane(model: model, fontSize: $fontSize)
                .padding(.leading, 8).padding(.vertical, 4)
                .opacity(model.state.isOver ? 0.35 : 1)
                .animation(.easeOut(duration: 0.25), value: model.state.isOver)
            if !model.hasOutput, !model.state.isOver { connectingCard }
            if model.state.isOver { exitCard }
        }
        .navigationTitle(model.title.isEmpty ? model.hostName : model.title)
        .navigationSubtitle(model.title.isEmpty ? "Terminal" : model.hostName)
        .toolbar {
            ToolbarItemGroup {
                PathBadge(route: model.route)
                if model.state == .reconnecting {
                    ProgressView().controlSize(.small).help("Reconnecting…")
                }
                Button { model.reconnect() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reconnect")
                    .disabled(model.state.isOver)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            AppActivation.shared.windowOpened()
            model.start()
        }
        .onDisappear {
            model.end()
            AppActivation.shared.windowClosed()
        }
        // Back from sleep: the network path is new, so restart ICE straight away.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            if !model.state.isOver { model.reconnect() }
        }
    }

    private var connectingCard: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(statusText).font(Theme.body(13)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .farhandSurface()
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private var statusText: String {
        switch model.state {
        case .connecting(let s): s
        case .reconnecting: "Reconnecting…"
        default: "Opening terminal…"
        }
    }

    private var exitCard: some View {
        let (message, isError): (String, Bool) = switch model.state {
        case .exited(let s): (s, false)
        case .failed(let s): (s, true)
        default: ("", false)
        }
        return VStack(spacing: 14) {
            Image(systemName: isError ? "exclamationmark.triangle" : "terminal")
                .font(.system(size: 26))
                .foregroundStyle(isError ? Theme.danger : Theme.accent)
            Text(message).font(Theme.body(14)).foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Reconnect") { model.restart() }
                    .buttonStyle(AccentButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(maxWidth: 360)
        .farhandSurface()
        .padding(32)
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }
}

enum MacTerminalTheme {
    static let defaultFontSize: Double = 13
    static let fontRange: ClosedRange<Double> = 9...28
    static let background = TerminalPalette.background
    static let foreground = TerminalPalette.foreground
    static let accent = TerminalPalette.accent

    static func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func termColor(_ hex: UInt32) -> SwiftTerm.Color {
        // 16-bit channels: 0xAB -> 0xABAB.
        SwiftTerm.Color(red: UInt16((hex >> 16) & 0xFF) * 257, green: UInt16((hex >> 8) & 0xFF) * 257, blue: UInt16(hex & 0xFF) * 257)
    }

    static func font(_ size: Double) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
    }

    static func apply(to tv: TerminalView, fontSize: Double) {
        tv.font = font(fontSize)
        tv.installColors(TerminalPalette.ansi.map(termColor))
        tv.nativeBackgroundColor = color(background)
        tv.nativeForegroundColor = color(foreground)
        tv.caretColor = color(accent)
        tv.selectedTextBackgroundColor = color(accent, alpha: 0.32)
    }
}

/// SwiftTerm's view plus the text-size and find shortcuts. Farhand runs as a menu bar
/// app, so these aren't in a menu bar menu of their own.
final class FarhandTerminalView: TerminalView {
    var onFontSize: ((Double) -> Void)?

    private var keyMonitor: Any?

    // SwiftTerm's keyDown can't be overridden here and would type ⌘= as "=", so ⌘
    // chords for this view are taken before it sees them.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        guard window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.window?.firstResponder === self else { return event }
            return self.handleShortcut(event) ? nil : event
        }
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command || mods == [.command, .shift], let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let size = Double(font.pointSize)
        switch key {
        case "=", "+": setFontSize(size + 1)
        case "-", "_": setFontSize(size - 1)
        case "0": setFontSize(MacTerminalTheme.defaultFontSize)
        case "f":
            let item = NSMenuItem()
            item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            performFindPanelAction(item)
        case "g":
            let item = NSMenuItem()
            item.tag = Int((mods.contains(.shift) ? NSFindPanelAction.previous : .next).rawValue)
            performFindPanelAction(item)
        case "k":
            // Clear scrollback and screen, like Terminal; the shell redraws its prompt.
            getTerminal().resetToInitialState()
            send(txt: "\u{0c}")
        default:
            return false
        }
        return true
    }

    private func setFontSize(_ size: Double) {
        let s = min(MacTerminalTheme.fontRange.upperBound, max(MacTerminalTheme.fontRange.lowerBound, size))
        font = MacTerminalTheme.font(s)
        onFontSize?(s)
    }
}

/// The SwiftTerm view, wired to the model: output in, typed bytes and size out.
struct MacTerminalPane: NSViewRepresentable {
    let model: TerminalSessionModel
    @Binding var fontSize: Double

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> FarhandTerminalView {
        let tv = FarhandTerminalView(frame: CGRect(x: 0, y: 0, width: 720, height: 440))
        MacTerminalTheme.apply(to: tv, fontSize: fontSize)
        tv.terminalDelegate = context.coordinator
        tv.optionAsMetaKey = true
        let size = $fontSize
        tv.onFontSize = { size.wrappedValue = $0 }
        context.coordinator.attach(tv)
        return tv
    }

    func updateNSView(_ tv: FarhandTerminalView, context: Context) {}

    static func dismantleNSView(_ tv: FarhandTerminalView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject {
        let model: TerminalSessionModel
        weak var view: TerminalView?

        init(model: TerminalSessionModel) { self.model = model }

        func attach(_ tv: TerminalView) {
            view = tv
            model.onOutput = { [weak tv] data in tv?.feed(byteArray: ArraySlice(data)) }
            // A fresh shell after Reconnect starts on a clean screen (RIS).
            model.onReset = { [weak tv] in tv?.feed(text: "\u{1b}c") }
            DispatchQueue.main.async { [weak tv] in
                guard let tv else { return }
                tv.window?.makeFirstResponder(tv)
                let t = tv.getTerminal()
                self.model.resize(cols: t.cols, rows: t.rows)
            }
        }

        func detach() {
            model.onOutput = nil
            model.onReset = nil
        }
    }
}

// SwiftTerm calls its delegate on the main thread (it is an NSView).
extension MacTerminalPane.Coordinator: @preconcurrency TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        model.send(Data(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        model.resize(cols: newCols, rows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        model.title = String(title.prefix(120))
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        // Only web links; anything else a program prints stays inert.
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }

    func bell(source: TerminalView) { NSSound.beep() }

    func clipboardCopy(source: TerminalView, content: Data) {
        // OSC 52 from a program on the other Mac (e.g. tmux, vim "+y).
        guard let s = String(data: content, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
}
