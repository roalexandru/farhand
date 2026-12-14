import FarhandClient
import FarhandCore
import SwiftTerm
import SwiftUI
import UIKit

/// Full-screen terminal into a paired Mac (README §6, Terminal): a SwiftTerm view
/// themed with Farhand's tokens, a slim top bar and a key row above the keyboard.
struct TerminalScreen: View {
    @StateObject private var model: TerminalSessionModel
    var onClose: () -> Void
    @AppStorage("terminalFontSize") private var fontSize: Double = TerminalTheme.defaultFontSize
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var textSource = TerminalTextSource()
    @State private var selecting: TerminalText?

    init(model: @autoclosure @escaping () -> TerminalSessionModel, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: model())
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            Theme.stage.ignoresSafeArea()
            VStack(spacing: 0) {
                TerminalTopBar(model: model, onSelect: { selecting = TerminalText(text: textSource.text()) }) {
                    model.end()
                    onClose()
                }
                TerminalPane(model: model, fontSize: $fontSize, textSource: textSource)
                    .padding(.leading, 8).padding(.trailing, 4)
                    .opacity(model.state.isOver ? 0.35 : 1)
                    // A tap on the dead terminal would bring the keyboard back.
                    .allowsHitTesting(!model.state.isOver)
                    .animation(.easeOut(duration: 0.25), value: model.state.isOver)
            }
            if !model.hasOutput, !model.state.isOver { connectingCard }
            if model.state.isOver { exitCard }
            // The app-switcher snapshot is taken after the app leaves .active; don't keep
            // the terminal's contents there (same rule as the remote screen, F-12).
            if scenePhase != .active { privacyCover }
        }
        .sheet(item: $selecting) { t in TerminalTextSheet(text: t.text, fontSize: fontSize) }
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .onAppear {
            model.start()
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            model.end()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: scenePhase) { _, p in
            if p == .active, model.state == .reconnecting { model.reconnect() }
        }
        .onChange(of: model.state.isOver) { _, over in
            // Nothing to type into once the shell is gone; let the card have the screen.
            // Reconnect: back to typing.
            guard over else { _ = textSource.view?.becomeFirstResponder(); return }
            _ = textSource.view?.resignFirstResponder()
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private var connectingCard: some View {
        VStack(spacing: 12) {
            ProgressView().tint(Theme.accent)
            Text(statusText).font(Theme.body(14)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
        .transition(.opacity)
        .allowsHitTesting(false)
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
        return VStack(spacing: 16) {
            Image(systemName: isError ? "exclamationmark.triangle" : "terminal")
                .font(Theme.font(30))
                .foregroundStyle(isError ? Theme.danger : Theme.accent)
            Text(message).font(Theme.body(15)).foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // Done in the top bar closes; the card offers only the way back in.
            Button("Reconnect") { model.restart() }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accentButton)
                .accessibilityIdentifier("terminal-reconnect")
        }
        .padding(24)
        .frame(maxWidth: 340)
        .farhandSurface(Theme.stageSurface)
        .padding(32)
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }

    private var privacyCover: some View {
        ZStack {
            Theme.stage
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(Theme.textTertiary)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Host name, connection dot, and Done.
struct TerminalTopBar: View {
    @ObservedObject var model: TerminalSessionModel
    var onSelect: () -> Void = {}
    var onDone: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
                .shadow(color: dotColor.opacity(0.6), radius: model.state == .live ? 4 : 0)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.hostName).font(Theme.font(15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(subtitle).font(Theme.body(11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            PathBadge(route: model.route)
            Button(action: onSelect) {
                Image(systemName: "text.cursor").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .frame(width: 32, height: 32)
                    .background(Theme.surfaceRaised, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.stroke))
            }
            .accessibilityLabel("Select text")
            .accessibilityIdentifier("terminal-select-text")
            Button(action: onDone) {
                Text("Done").font(Theme.font(14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 14).frame(height: 32)
                    .background(Theme.surfaceRaised, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.stroke))
            }
            .accessibilityLabel("Close terminal")
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
        .background(Theme.stage)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    private var dotColor: SwiftUI.Color {
        switch model.state {
        case .live: Theme.accent
        case .connecting, .reconnecting: Theme.controlled
        case .exited: Theme.textTertiary
        case .failed: Theme.danger
        }
    }

    private var subtitle: String {
        switch model.state {
        case .live: model.title.isEmpty ? "Terminal" : model.title
        case .connecting: "Connecting…"
        case .reconnecting: "Reconnecting…"
        case .exited: "Exited"
        case .failed: "Couldn't connect"
        }
    }
}

// MARK: - Theme

/// The terminal's colors, derived from Farhand's tokens: teal accents, amber for
/// yellow, the danger red, all readable on the 0x0B0D10 background.
enum TerminalTheme {
    static let defaultFontSize: Double = 13
    static let fontRange: ClosedRange<Double> = 9...24
    static let background = TerminalPalette.background
    static let foreground = TerminalPalette.foreground
    static let accent = TerminalPalette.accent
    static let ansi = TerminalPalette.ansi

    static func uiColor(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func termColor(_ hex: UInt32) -> SwiftTerm.Color {
        // 16-bit channels: 0xAB -> 0xABAB.
        SwiftTerm.Color(red: UInt16((hex >> 16) & 0xFF) * 257, green: UInt16((hex >> 8) & 0xFF) * 257, blue: UInt16(hex & 0xFF) * 257)
    }

    static func font(_ size: Double) -> UIFont {
        // SF Mono on iOS.
        UIFont.monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
    }

    static func apply(to tv: TerminalView, fontSize: Double) {
        tv.font = font(fontSize)
        tv.installColors(ansi.map(termColor))
        tv.nativeBackgroundColor = uiColor(background)
        tv.nativeForegroundColor = uiColor(foreground)
        tv.backgroundColor = uiColor(background)
        tv.caretColor = uiColor(accent)
        tv.selectedTextBackgroundColor = uiColor(accent, alpha: 0.32)
        tv.keyboardAppearance = .dark
        tv.indicatorStyle = .white
    }
}

// MARK: - SwiftTerm bridge

/// The SwiftTerm view, wired to the model: output in, typed bytes and size out.
struct TerminalPane: UIViewRepresentable {
    let model: TerminalSessionModel
    @Binding var fontSize: Double
    var textSource: TerminalTextSource? = nil

    func makeCoordinator() -> Coordinator { Coordinator(model: model, fontSize: $fontSize) }

    func makeUIView(context: Context) -> TerminalView {
        let tv = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        TerminalTheme.apply(to: tv, fontSize: fontSize)
        tv.terminalDelegate = context.coordinator
        tv.optionAsMetaKey = true
        context.coordinator.attach(tv)
        textSource?.view = tv
        #if DEBUG
        // UI tests: a steady caret (DECSCUSR 2). The blinking one is a repeating animation,
        // and XCUITest waits for the app to go idle before every step.
        if ProcessInfo.processInfo.arguments.contains("-steadyCaret") { tv.feed(text: "\u{1b}[2 q") }
        #endif
        return tv
    }

    func updateUIView(_ tv: TerminalView, context: Context) {}

    static func dismantleUIView(_ tv: TerminalView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject {
        let model: TerminalSessionModel
        let keys = TerminalKeyState()
        var fontSize: Binding<Double>
        weak var view: TerminalView?
        private var pinchBase: Double = TerminalTheme.defaultFontSize
        private var ctrlObserver: NSObjectProtocol?

        init(model: TerminalSessionModel, fontSize: Binding<Double>) {
            self.model = model
            self.fontSize = fontSize
        }

        func attach(_ tv: TerminalView) {
            view = tv
            model.onOutput = { [weak tv] data in tv?.feed(byteArray: ArraySlice(data)) }
            // A fresh shell after Reconnect starts on a clean screen (RIS).
            model.onReset = { [weak tv] in tv?.feed(text: "\u{1b}c") }
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            tv.addGestureRecognizer(pinch)
            let bar = TerminalAccessoryView(keys: keys) { [weak self] key in self?.press(key) }
            tv.inputAccessoryView = bar
            // SwiftTerm clears its Ctrl latch after the next key; mirror that in the bar.
            ctrlObserver = NotificationCenter.default.addObserver(forName: .terminalViewControlModifierReset, object: tv, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keys.ctrl = false }
            }
            DispatchQueue.main.async { [weak tv] in
                guard let tv else { return }
                _ = tv.becomeFirstResponder()
                let t = tv.getTerminal()
                self.model.resize(cols: t.cols, rows: t.rows)
            }
        }

        func detach() {
            model.onOutput = nil
            model.onReset = nil
            if let ctrlObserver { NotificationCenter.default.removeObserver(ctrlObserver) }
        }

        // MARK: keys

        func press(_ key: TerminalKey) {
            guard let tv = view else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            let appCursor = tv.getTerminal().applicationCursor
            switch key {
            case .esc: tv.send(EscapeSequences.cmdEsc)
            case .tab: tv.send(EscapeSequences.cmdTab)
            case .ctrl:
                tv.controlModifier.toggle()
                keys.ctrl = tv.controlModifier
            case .up: tv.send(appCursor ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal)
            case .down: tv.send(appCursor ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal)
            case .left: tv.send(appCursor ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal)
            case .right: tv.send(appCursor ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal)
            case .text(let s): tv.insertText(s)
            case .paste: tv.paste(nil)
            case .hideKeyboard: _ = tv.resignFirstResponder()
            }
        }

        @objc func pinched(_ g: UIPinchGestureRecognizer) {
            guard let tv = view else { return }
            switch g.state {
            case .began:
                pinchBase = fontSize.wrappedValue
            case .changed:
                let size = min(TerminalTheme.fontRange.upperBound, max(TerminalTheme.fontRange.lowerBound, (pinchBase * Double(g.scale) * 2).rounded() / 2))
                if abs(Double(tv.font.pointSize) - size) >= 0.5 { tv.font = TerminalTheme.font(size) }
            case .ended, .cancelled:
                fontSize.wrappedValue = Double(tv.font.pointSize)
            default:
                break
            }
        }

    }
}

// SwiftTerm calls its delegate on the main thread (it is a UIView).
extension TerminalPane.Coordinator: @preconcurrency TerminalViewDelegate {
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
        UIApplication.shared.open(url)
    }

    func bell(source: TerminalView) {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.6)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        // OSC 52 from a program on the Mac (e.g. tmux, vim "+y): only with Share Clipboard
        // on, capped, and local to this device like any text from the Mac.
        if let s = LocalPasteboard.terminalCopy(content, sharing: ClipboardSharing.enabled(for: model.hostID)) { LocalPasteboard.write(text: s) }
    }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
}

// MARK: - Selecting text

/// The terminal view's text, for the Select Text sheet. SwiftTerm's own selection on iOS
/// only reaches a word (long press) or a line (triple tap): extending it needs a drag that
/// starts on an invisible selection end, and the scroll view takes the drag first.
@MainActor
final class TerminalTextSource: ObservableObject {
    weak var view: TerminalView?

    /// Scrollback plus screen, without trailing blank lines.
    func text() -> String {
        guard let t = view?.getTerminal() else { return "" }
        let s = String(decoding: t.getBufferAsData(), as: UTF8.self)
        return Self.trimmed(s)
    }

    nonisolated static func trimmed(_ s: String) -> String {
        var lines = s.components(separatedBy: "\n").map { line in
            var l = Substring(line)
            while let last = l.last, last == " " || last == "\r" { l = l.dropLast() }
            return String(l)
        }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        return lines.joined(separator: "\n")
    }
}

struct TerminalText: Identifiable {
    let id = UUID()
    let text: String
}

/// The terminal's output in a native text view: selection handles, the magnifier,
/// Select All and Copy across any number of lines.
struct TerminalTextSheet: View {
    let text: String
    let fontSize: Double
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            SelectableText(text: text.isEmpty ? "No output yet." : text, fontSize: fontSize)
                .background(SwiftUI.Color(uiColor: TerminalTheme.uiColor(TerminalTheme.background)))
                .navigationTitle("Select Text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        Button(copied ? "Copied" : "Copy All") {
                            UIPasteboard.general.string = text
                            copied = true
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }
                        .disabled(text.isEmpty)
                        .accessibilityIdentifier("terminal-copy-all")
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

private struct SelectableText: UIViewRepresentable {
    let text: String
    let fontSize: Double

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.text = text
        v.font = TerminalTheme.font(fontSize)
        v.textColor = TerminalTheme.uiColor(TerminalTheme.foreground)
        v.backgroundColor = TerminalTheme.uiColor(TerminalTheme.background)
        v.tintColor = TerminalTheme.uiColor(TerminalTheme.accent)
        v.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 24, right: 10)
        v.dataDetectorTypes = []
        v.accessibilityIdentifier = "terminal-text"
        // Newest output at the bottom, where the terminal was.
        DispatchQueue.main.async { [weak v] in
            guard let v, !v.text.isEmpty else { return }
            v.scrollRangeToVisible(NSRange(location: (v.text as NSString).length - 1, length: 1))
        }
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {}
}

// MARK: - Key row above the keyboard

enum TerminalKey: Equatable {
    case esc, tab, ctrl, up, down, left, right, paste, hideKeyboard
    case text(String)
}

@MainActor
final class TerminalKeyState: ObservableObject {
    @Published var ctrl = false
}

/// Hosts the SwiftUI key row as the terminal's input accessory, on the keyboard's own
/// material so it reads as part of the keyboard.
final class TerminalAccessoryView: UIInputView {
    private let host: UIHostingController<TerminalKeyBar>
    static let height: CGFloat = 48

    init(keys: TerminalKeyState, onKey: @escaping (TerminalKey) -> Void) {
        host = UIHostingController(rootView: TerminalKeyBar(keys: keys, onKey: onKey))
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: Self.height), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: Self.height) }
}

struct TerminalKeyBar: View {
    @ObservedObject var keys: TerminalKeyState
    var onKey: (TerminalKey) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    key("esc", .esc)
                    ctrlKey
                    key("tab", .tab)
                    divider
                    repeatKey("arrow.left", "Left", .left)
                    repeatKey("arrow.up", "Up", .up)
                    repeatKey("arrow.down", "Down", .down)
                    repeatKey("arrow.right", "Right", .right)
                    divider
                    key("|", .text("|")); key("~", .text("~")); key("/", .text("/")); key("-", .text("-"))
                    divider
                    symbolKey("doc.on.clipboard", "Paste", .paste)
                }
                .padding(.horizontal, 8)
            }
            symbolKey("keyboard.chevron.compact.down", "Hide keyboard", .hideKeyboard)
                .padding(.trailing, 8).padding(.leading, 4)
        }
        .frame(height: TerminalAccessoryView.height)
        .environment(\.colorScheme, .dark)
    }

    private var divider: some View {
        Rectangle().fill(Theme.stroke).frame(width: 1, height: 20).padding(.horizontal, 2)
    }

    private var ctrlKey: some View {
        Button { onKey(.ctrl) } label: {
            Text("ctrl").font(Theme.mono(13, weight: .semibold))
                .foregroundStyle(keys.ctrl ? Theme.ink : Theme.textPrimary)
                .padding(.horizontal, 11).frame(minWidth: 40, minHeight: 34)
                .background(keys.ctrl ? Theme.accent : Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))
                .animation(.easeOut(duration: 0.12), value: keys.ctrl)
        }
        .buttonStyle(KeyPressStyle())
        .accessibilityLabel("Control")
        .accessibilityValue(keys.ctrl ? "on for next key" : "off")
    }

    private func key(_ label: String, _ k: TerminalKey) -> some View {
        Button { onKey(k) } label: { keyCap { Text(label).font(Theme.mono(14, weight: .medium)) } }
            .buttonStyle(KeyPressStyle())
            .accessibilityLabel(Self.spoken[label] ?? label)
    }

    private func symbolKey(_ symbol: String, _ label: String, _ k: TerminalKey) -> some View {
        Button { onKey(k) } label: { keyCap { Image(systemName: symbol).font(.system(size: 14, weight: .medium)) } }
            .buttonStyle(KeyPressStyle())
            .accessibilityLabel(label)
    }

    private func repeatKey(_ symbol: String, _ label: String, _ k: TerminalKey) -> some View {
        RepeatKey(onFire: { onKey(k) }) { keyCap { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)) } }
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onKey(k) }
    }

    private func keyCap<L: View>(@ViewBuilder _ label: () -> L) -> some View {
        label()
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 9).frame(minWidth: 34, minHeight: 34)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))
    }

    static let spoken = ["esc": "Escape", "tab": "Tab", "|": "Pipe", "~": "Tilde", "/": "Slash", "-": "Dash"]
}

/// Dims a key while it's held.
struct KeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}

/// A key that fires once on touch-down and then repeats while held (arrows).
struct RepeatKey<Label: View>: View {
    var onFire: () -> Void
    @ViewBuilder var label: () -> Label
    @State private var pressed = false
    @State private var timer: Timer?

    var body: some View {
        label()
            .opacity(pressed ? 0.6 : 1)
            .scaleEffect(pressed ? 0.96 : 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        onFire()
                        let fire = onFire
                        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in
                            MainActor.assumeIsolated {
                                timer = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { _ in
                                    MainActor.assumeIsolated { fire() }
                                }
                            }
                        }
                    }
                    .onEnded { _ in
                        pressed = false
                        timer?.invalidate()
                        timer = nil
                    }
            )
            .onDisappear { timer?.invalidate() }
    }
}

// MARK: - Entry points

/// The small Terminal action on a host card, next to the connect chevron.
struct TerminalCardButton: View {
    var action: () -> Void

    /// Same size and shape as the card's ⋯ button (MoreCardButton), so the two read as a pair.
    static let size: CGFloat = 30

    var body: some View {
        Button(action: action) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: Self.size, height: Self.size)
                .background(.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(KeyPressStyle())
        // Sits on a host card's dark lower edge in both appearances.
        .environment(\.colorScheme, .dark)
        .accessibilityLabel("Open Terminal")
    }
}

/// Debug builds: launching with `-FarhandTerminalDemo` opens the Terminal screen on a
/// local pretend shell (no Mac needed), for UI work and screenshots.
struct TerminalDemoLaunch: ViewModifier {
    @State private var showing = Self.requested

    static var requested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-FarhandTerminalDemo")
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $showing) {
            TerminalScreen(model: TerminalSessionModel(hostName: "Mac mini") {
                DemoTerminalLink(script: ["ls", "git status", "colors"]
                                 + (ProcessInfo.processInfo.arguments.contains("-FarhandTerminalDemoExit") ? ["exit"] : []))
            }) { showing = false }
            #if DEBUG
            .task { await Self.writeSnapshotIfRequested() }
            #endif
        }
    }

    #if DEBUG
    /// `-FarhandSnapshot <file name>`: after a moment, draws every window of the app
    /// (keyboard included) into tmp/<file name>, for checking the UI without a display.
    @MainActor
    static func writeSnapshotIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-FarhandSnapshot"), i + 1 < args.count else { return }
        try? await Task.sleep(for: .seconds(3))
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let bounds = scene.screen.bounds
        let image = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            for w in scene.windows.sorted(by: { $0.windowLevel < $1.windowLevel }) where !w.isHidden {
                w.drawHierarchy(in: w.frame, afterScreenUpdates: true)
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(args[i + 1])
        try? image.pngData()?.write(to: url)
    }
    #endif
}
