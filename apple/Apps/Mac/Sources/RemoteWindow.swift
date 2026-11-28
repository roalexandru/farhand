import AppKit
import FarhandClient
import FarhandCore
import SwiftUI

/// Container: Metal video + input layer, reporting its size to the viewport.
final class RemoteContainerView: NSView {
    let model: RemoteSessionModel
    let input = RemoteInputView()

    init(model: RemoteSessionModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(red: 11 / 255, green: 13 / 255, blue: 16 / 255, alpha: 1).cgColor
        model.videoView.autoresizingMask = [.width, .height]
        input.autoresizingMask = [.width, .height]
        input.model = model
        addSubview(model.videoView)
        addSubview(input)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        model.videoView.frame = bounds
        input.frame = bounds
        MainActor.assumeIsolated {
            model.layout(viewSize: bounds.size, backingScale: window?.backingScaleFactor ?? 2)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}

struct RemoteCanvas: NSViewRepresentable {
    let model: RemoteSessionModel
    @Binding var captureKeyboard: Bool
    var passSystemShortcuts: Bool
    var onTapUnavailable: () -> Void

    func makeNSView(context: Context) -> RemoteContainerView {
        let v = RemoteContainerView(model: model)
        v.input.onReleaseCapture = { captureKeyboard = false }
        v.input.onTapUnavailable = onTapUnavailable
        return v
    }

    func updateNSView(_ v: RemoteContainerView, context: Context) {
        if v.input.captureKeyboard != captureKeyboard { v.input.captureKeyboard = captureKeyboard }
        if v.input.passSystemShortcuts != passSystemShortcuts { v.input.passSystemShortcuts = passSystemShortcuts }
        if captureKeyboard { v.window?.makeFirstResponder(v.input) }
    }
}

/// One window per remote Mac.
struct RemoteWindow: View {
    @StateObject private var model: RemoteSessionModel
    @State private var captureKeyboard = true
    @AppStorage("client.passSystemShortcuts") private var passSystemShortcuts = false
    @AppStorage("client.showHUD") private var showHUD = false
    @State private var tapHint = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    init(model: @autoclosure @escaping () -> RemoteSessionModel) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RemoteCanvas(model: model, captureKeyboard: $captureKeyboard, passSystemShortcuts: passSystemShortcuts) { tapHint = true }
            ConnectingOverlay(model: model).allowsHitTesting(false)
            VStack(alignment: .trailing, spacing: 8) {
                PathBadge(route: model.stats.route)
                if showHUD { StatsHUD(model: model) }
                if !captureKeyboard {
                    Text("Keyboard released · click the screen to send keys again")
                        .font(Theme.body(11)).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.surfaceRaised, in: Capsule())
                }
            }
            .padding(10)
            .allowsHitTesting(false)
            TransferPill(model: model)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        // Drop files from Finder onto the window to send them to the other Mac's Downloads.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard model.hostFeatures.files, !files.isEmpty else { return false }
            model.sendFiles(files)
            return true
        }
        .background(Theme.background)
        .navigationTitle(model.host.name)
        .toolbar { toolbar }
        .onAppear {
            AppActivation.shared.windowOpened()
            model.incomingDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            model.start()
        }
        .onDisappear {
            model.end()
            AppActivation.shared.windowClosed()
        }
        .onChange(of: model.display) { _, d in
            if case .ended = d { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { dismiss() } }
        }
        .alert("Allow Accessibility to pass ⌘Tab", isPresented: $tapHint) {
            Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
            Button("Not now", role: .cancel) { passSystemShortcuts = false }
        } message: {
            Text("Sending system shortcuts like ⌘Tab to the remote Mac needs Accessibility permission for Farhand on this Mac.")
        }
        .preferredColorScheme(.dark)
        .simultaneousGesture(TapGesture().onEnded { captureKeyboard = true })
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Picker("Scale", selection: Binding(get: { model.viewport.mode }, set: { model.setScaleMode($0) })) {
                Text("Fit").tag(Viewport.Mode.fit)
                Text("1:1").tag(Viewport.Mode.actual)
            }
            .pickerStyle(.segmented)
            .help("Fit the remote screen to the window, or show it pixel for pixel")

            if model.displays.count > 1 {
                Menu {
                    Picker("Display", selection: Binding(get: { model.currentDisplayID }, set: { model.selectDisplay($0) })) {
                        ForEach(model.displays, id: \.displayID) { d in
                            Text(d.isMain ? "\(d.name) (main)" : d.name).tag(d.displayID)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "display.2")
                }
                .help("Choose which of the other Mac's displays to show")
            }

            if model.hostFeatures.files {
                Menu {
                    Button("Send Files…") { pickFiles() }
                    Button("Send Clipboard") { model.sendClipboard() }
                    Divider()
                    Button("Get What's Copied There") { model.getFromHost() }
                    if let last = model.receivedFiles.last {
                        Button("Show Received in Finder") { NSWorkspace.shared.activateFileViewerSelecting([last]) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down.square")
                }
                .help("Send files or the clipboard, or get what's copied on the other Mac (you can also drop files on the window)")
            }

            Menu {
                Picker("Quality", selection: Binding(get: { model.quality }, set: { model.setQuality($0) })) {
                    Text("Auto").tag(FHQualityPreset.auto)
                    Text("High").tag(FHQualityPreset.high)
                    Text("Balanced").tag(FHQualityPreset.balanced)
                    Text("Low").tag(FHQualityPreset.low)
                }
                if model.canChangeResolution {
                    Menu("Resolution") {
                        ResolutionPicker(model: model, fitTitle: "Fit This Window")
                    }
                }
                Toggle("Send ⌘Tab and system shortcuts", isOn: $passSystemShortcuts)
                Toggle("Show stats", isOn: $showHUD)
                Divider()
                Button("Reconnect") { model.reconnect() }
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .help("Session options")

            Button { openWindow(id: "terminal", value: model.host.deviceID) } label: { Image(systemName: "terminal") }
                .help("Open a terminal on \(model.host.name)")

            Button {
                Telemetry.feature(.fullscreen)
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .help("Full screen")

            Button(role: .destructive) {
                model.end()
                dismiss()
            } label: { Text("End") }
                .help("End the session")
        }
    }
}

extension RemoteWindow {
    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Send"
        panel.message = "Files go to the Downloads folder on \(model.host.name)."
        guard panel.runModal() == .OK else { return }
        model.sendFiles(panel.urls)
    }
}

/// Shows Farhand in the Dock and ⌘Tab while a window is open; menu-bar-only otherwise.
@MainActor
final class AppActivation {
    static let shared = AppActivation()
    private var open = 0
    /// Any Farhand window is on screen (the user is in the middle of something).
    var hasOpenWindows: Bool { open > 0 }

    func windowOpened() {
        open += 1
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
    }

    func windowClosed() {
        open = max(0, open - 1)
        if open == 0 { NSApp.setActivationPolicy(.accessory) }
    }
}
