import FarhandClient
import FarhandCore
import PhotosUI
import SwiftUI
import UIKit

struct SessionView: View {
    @StateObject private var model: RemoteSessionModel
    var onClose: () -> Void
    @State private var keyboardUp = false
    @State private var toolbarExpanded = true
    @AppStorage("inputMode") private var inputMode = TrackpadInterpreter.Mode.trackpad.rawValue
    @AppStorage("showHUD") private var showHUD = false
    /// Mode to return to when leaving pan mode from its pill.
    @AppStorage("lastPointerMode") private var lastPointerMode = TrackpadInterpreter.Mode.trackpad.rawValue
    @State private var modeToast: String?
    /// The route badge shows for a few seconds when the route is known or changes, then
    /// fades: it sat over the Mac's menu bar (the clock) and, on an open iPhone Duo, in
    /// the screen's rounded corner (2026-12-10).
    @State private var badgeRoute: SessionStats.Route?
    /// Taller than wide. Side insets then aren't avoided: the picture sits mid-screen,
    /// away from a camera at the top, and the closed iPhone Duo's 84 pt column down the
    /// right pushed the picture and the bar off centre, a fifth of the width unused
    /// (2026-12-10).
    @State private var portrait = false
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @Environment(\.scenePhase) private var scenePhase

    init(model: @autoclosure @escaping () -> RemoteSessionModel, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: model())
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            Theme.stage.ignoresSafeArea()
            // Full height, but in landscape clear of side insets (Dynamic Island, the
            // iPhone Duo's camera column) so nothing you touch sits under them.
            Surface(model: model, keyboardUp: $keyboardUp)
                .ignoresSafeArea(.container, edges: portrait ? .all : .vertical)
                // iPad: drop files from another app onto the session to send them to the Mac.
                .dropDestination(for: PickedFile.self) { files, _ in
                    guard model.hostFeatures.files, !files.isEmpty else { return false }
                    model.sendFiles(files.map(\.url))
                    return true
                }
            ConnectingOverlay(model: model).allowsHitTesting(false)
                .ignoresSafeArea(.container, edges: portrait ? .horizontal : [])
            VStack {
                HStack(alignment: .top) {
                    if showHUD { StatsHUD(model: model) }
                    Spacer()
                    if let badgeRoute { PathBadge(route: badgeRoute).transition(.opacity) }
                }
                // Clear of the screen's rounded corners.
                .padding(.horizontal, 28).padding(.top, 10)
                if model.hostStatus.screenLocked, model.display == .live {
                    LockedPill(unlock: model.unlocker) { keyboardUp = false }
                }
                if inputMode == TrackpadInterpreter.Mode.pan.rawValue { panPill }
                if let modeToast { toast(modeToast) }
                Spacer()
                // Above the bar's usual place (it can be moved; this keeps clear of it there).
                TransferPill(model: model).padding(.horizontal, 12)
                    .padding(.bottom, SessionToolbar.reservedHeight + (keyboardUp ? SessionToolbar.keysHeight + 8 : 0))
            }
            // The bar floats on its own layer and can be dragged anywhere above the keys strip;
            // the strip stays on top of the keyboard.
            SessionBarLayer(keyboardUp: keyboardUp) { toolbar($0) }
                .ignoresSafeArea(.container, edges: portrait ? .horizontal : [])
            Group {
                if case .ended(let msg) = model.display { endedCard(msg) }
                if case .failed(let msg) = model.display { endedCard(msg) }
            }
            .ignoresSafeArea(.container, edges: portrait ? .horizontal : [])
            // The app-switcher snapshot is taken after the app leaves .active; cover the
            // live remote screen so it isn't kept there sharp (F-12/F-31 follow-up).
            if scenePhase != .active { privacyCover }
        }
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width } action: { portrait = $0 }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { model.sendFiles(await PickedFile.importScoped(urls)) }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 20, matching: .any(of: [.images, .videos]))
        // Edit… › If Disconnected › Close.
        .onChange(of: model.wantsClose) { _, close in if close { onClose() } }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task {
                var urls: [URL] = []
                for item in items { if let f = try? await item.loadTransferable(type: PickedFile.self) { urls.append(f.url) } }
                model.sendFiles(urls)
            }
        }
        .unlockSheet(model.unlocker)
        // A remote screen: always dark chrome (toolbar, menus, cards), whatever the system appearance.
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            model.interpreter.mode = TrackpadInterpreter.Mode(rawValue: inputMode) ?? .trackpad
            model.onFirstFrame = { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            model.incomingDirectory = ReceivedFiles.directory
            PickedFile.clearOutbox()
            model.start()
            showBadge(model.stats.route)
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            model.end()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: inputMode) { old, m in
            let mode = TrackpadInterpreter.Mode(rawValue: m) ?? .trackpad
            model.interpreter.mode = mode
            if mode == .pan, old != m { lastPointerMode = old }
            showModeToast(SessionToolbar.title(for: mode))
            if old != m {
                switch mode {
                case .trackpad: Telemetry.feature(.inputTrackpad)
                case .touch: Telemetry.feature(.inputTouch)
                case .pan: Telemetry.feature(.inputPan)
                }
            }
        }
        .onChange(of: model.stats.route) { _, route in showBadge(route) }
        .onChange(of: model.hostStatus.screenLocked) { _, locked in
            if !locked { model.unlocker.macUnlocked() }
        }
        .onChange(of: keyboardUp) { _, up in
            if up { Telemetry.feature(.keyboardOpened) }
        }
        .onChange(of: scenePhase) { _, p in
            if p != .active { model.unlocker.cancel() }
            if p == .background { model.saveSnapshot() }
            if p == .active, model.display == .reconnecting { model.reconnect() }
        }
    }

    private func toolbar(_ part: SessionToolbar.Part) -> SessionToolbar {
        SessionToolbar(model: model, part: part, expanded: $toolbarExpanded, keyboardUp: $keyboardUp,
                       inputMode: $inputMode, showHUD: $showHUD,
                       pickFiles: { pickingFiles = true }, pickPhotos: { pickingPhotos = true }) {
            model.end()
            onClose()
        }
    }

    private var privacyCover: some View {
        ZStack {
            Theme.stage
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(Theme.textTertiary)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Always visible in pan mode so "why don't my taps click?" answers itself; tap to leave.
    private var panPill: some View {
        Button {
            inputMode = TrackpadInterpreter.Mode(rawValue: lastPointerMode).flatMap { $0 == .pan ? nil : $0 }?.rawValue
                ?? TrackpadInterpreter.Mode.trackpad.rawValue
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                Text("Pan only · tap to control")
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12).frame(height: 30)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .accessibilityLabel("Pan mode. Tap to go back to controlling the Mac")
        .padding(.top, 6)
    }

    private func toast(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 14).frame(height: 34)
            .background(.ultraThinMaterial, in: Capsule())
            .transition(.opacity)
            .padding(.top, 8)
            .allowsHitTesting(false)
    }

    private func showBadge(_ route: SessionStats.Route) {
        guard PathBadge.isShown(route) else { badgeRoute = nil; return }
        withAnimation(.easeOut(duration: 0.15)) { badgeRoute = route }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if badgeRoute == route { withAnimation(.easeIn(duration: 0.4)) { badgeRoute = nil } }
        }
    }

    private func showModeToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { modeToast = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if modeToast == text { withAnimation(.easeIn(duration: 0.3)) { modeToast = nil } }
        }
    }

    private func endedCard(_ msg: String) -> some View {
        VStack(spacing: 14) {
            Text(msg).font(Theme.body(15)).multilineTextAlignment(.center)
            if model.reconnectPending {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.textSecondary)
                    Text("Reconnecting…").font(Theme.body(14)).foregroundStyle(Theme.textSecondary)
                }
            }
            HStack(spacing: 12) {
                Button("Close") { onClose() }.buttonStyle(.bordered).tint(Theme.textSecondary)
                Button("Reconnect") { model.restart() }.buttonStyle(AccentButtonStyle())
                    .accessibilityIdentifier("session-reconnect")
            }
        }
        .padding(22)
        .farhandSurface(Theme.stageSurface)
        .padding(40)
    }
}

/// The toolbar's menus hold a snapshot of what they show and compare equal while it's the
/// same (`.equatable()`). They don't observe the model: it publishes stats every second and
/// the viewport on every pan, and a menu rebuilt while it's open redraws, jumps its scroll
/// position and flickers over the moving video (iPhone, 2026-11-29).
private func menuIcon(_ symbol: String) -> some View {
    // Same look as SessionToolbar.icon(_:on:) when off.
    Image(systemName: symbol).font(.system(size: 16, weight: .medium))
        .frame(width: 36, height: 36)
        .foregroundStyle(Theme.textPrimary)
}

/// Display, quality, resolution, privacy screen, zoom, stats, reconnect.
struct SessionOptionsMenu: View, Equatable {
    private let displays: [FHDisplayInfo]
    private let currentDisplayID: UInt32
    private let quality: FHQualityPreset
    private let resolution: ResolutionPicker?
    private let zoomed: Bool
    private let showsStats: Bool
    /// The Mac lets this device hide its screen; what was chosen; what it shows.
    private let canHideScreen: Bool
    private let privacyChoice: FHPrivacyScreen
    private let privacyShown: FHPrivacyScreen
    @Binding private var showHUD: Bool
    private unowned let model: RemoteSessionModel

    init(model: RemoteSessionModel, showHUD: Binding<Bool>) {
        self.model = model
        displays = model.displays
        currentDisplayID = model.currentDisplayID
        quality = model.quality
        // Only HiDPI modes on a phone: the low-resolution ones are blurry here anyway.
        resolution = model.canChangeResolution ? ResolutionPicker(model: model, fitTitle: "Fit Screen", includeLowResolution: false) : nil
        zoomed = model.viewport.zoom > 1
        canHideScreen = model.canHideScreen
        privacyChoice = model.privacyChoice
        privacyShown = model.privacyScreen
        showsStats = showHUD.wrappedValue
        _showHUD = showHUD
    }

    static func == (a: Self, b: Self) -> Bool {
        a.displays == b.displays && a.currentDisplayID == b.currentDisplayID && a.quality == b.quality
            && a.resolution == b.resolution && a.zoomed == b.zoomed && a.showsStats == b.showsStats
            && a.canHideScreen == b.canHideScreen && a.privacyChoice == b.privacyChoice && a.privacyShown == b.privacyShown
    }

    var body: some View {
        Menu {
            if displays.count > 1 {
                Picker("Display", selection: Binding(get: { currentDisplayID }, set: { model.selectDisplay($0) })) {
                    ForEach(displays, id: \.displayID) { d in
                        Text(d.isMain ? "\(d.name) (main)" : d.name).tag(d.displayID)
                    }
                }
            }
            Picker("Quality", selection: Binding(get: { quality }, set: { model.setQuality($0) })) {
                Text("Auto").tag(FHQualityPreset.auto)
                Text("High").tag(FHQualityPreset.high)
                Text("Balanced").tag(FHQualityPreset.balanced)
                Text("Low").tag(FHQualityPreset.low)
            }
            if let resolution {
                Menu {
                    resolution
                } label: {
                    Label("Resolution", systemImage: "rectangle.dashed")
                }
            }
            if canHideScreen {
                Menu {
                    Picker("Hide Mac's Screen", selection: Binding(get: { privacyChoice }, set: { model.setPrivacyScreen($0) })) {
                        ForEach(PrivacyChoice.menuModes, id: \.self) { Text(PrivacyChoice.title($0)).tag($0) }
                    }
                } label: {
                    Label(privacyShown == .off ? "Hide Mac's Screen" : "Mac's Screen Hidden",
                          systemImage: privacyShown == .off ? "eye.slash" : "eye.slash.fill")
                }
            }
            Button(zoomed ? "Reset zoom" : "Fit screen") { model.resetZoom() }
            Toggle("Show stats", isOn: $showHUD)
            Button("Reconnect") { model.reconnect() }
        } label: { menuIcon("slider.horizontal.3") }
            .accessibilityLabel("Quality")
    }
}

/// Files and clipboard, both ways (shown when the Mac allows file transfer).
struct FilesMenu: View, Equatable {
    private let received: [URL]
    private unowned let model: RemoteSessionModel
    private let pickFiles: () -> Void
    private let pickPhotos: () -> Void

    init(model: RemoteSessionModel, pickFiles: @escaping () -> Void, pickPhotos: @escaping () -> Void) {
        self.model = model
        received = model.receivedFiles
        self.pickFiles = pickFiles
        self.pickPhotos = pickPhotos
    }

    static func == (a: Self, b: Self) -> Bool { a.received == b.received }

    var body: some View {
        Menu {
            Button { pickFiles() } label: { Label("Send Files…", systemImage: "doc") }
            Button { pickPhotos() } label: { Label("Send Photos…", systemImage: "photo") }
            Button { model.sendClipboard() } label: { Label("Send Clipboard", systemImage: "doc.on.clipboard") }
            Divider()
            Button { model.getFromHost() } label: { Label("Get What's Copied on the Mac", systemImage: "square.and.arrow.down") }
            if !received.isEmpty {
                ShareLink(items: received) {
                    Label("Share Received Files (\(received.count))", systemImage: "square.and.arrow.up")
                }
            }
        } label: { menuIcon("arrow.up.arrow.down.square") }
            .accessibilityLabel("Files and clipboard")
    }
}

/// UIKit surface bridge; keeps the soft keyboard in sync with `keyboardUp`
/// (the view also stays first responder while a hardware keyboard is attached).
struct Surface: UIViewRepresentable {
    let model: RemoteSessionModel
    @Binding var keyboardUp: Bool

    func makeUIView(context: Context) -> TouchSurfaceView { TouchSurfaceView(model: model) }

    func updateUIView(_ v: TouchSurfaceView, context: Context) {
        let up = keyboardUp
        DispatchQueue.main.async { v.softKeyboardRequested = up }
    }
}

/// Floating toolbar, one row: keyboard, a click modifier, mode, files, options, end. The four
/// sticky modifiers live on the strip above the keyboard, where shortcuts are typed; the bar
/// keeps one for ⌘-click / ⇧-click (⌘ by default, long-press to pick another).
struct SessionToolbar: View {
    static func icon(for m: TrackpadInterpreter.Mode) -> String {
        switch m {
        case .trackpad: "rectangle.and.hand.point.up.left"
        case .touch: "hand.point.up"
        case .pan: "hand.raised"
        }
    }

    static func title(for m: TrackpadInterpreter.Mode) -> String {
        switch m {
        case .trackpad: "Trackpad mode"
        case .touch: "Touch mode"
        case .pan: "Pan mode"
        }
    }

    /// The floating bar, or the keys strip above the keyboard.
    enum Part { case bar, keys }

    /// The keys strip's height.
    static let keysHeight: CGFloat = 38
    /// What the bar takes at its usual place (bar + margin), for things kept clear of it.
    static let reservedHeight: CGFloat = 48 + FloatingPlacement.margin

    @ObservedObject var model: RemoteSessionModel
    var part: Part
    @Binding var expanded: Bool
    @Binding var keyboardUp: Bool
    @Binding var inputMode: String
    @Binding var showHUD: Bool
    @AppStorage("session.clickModifier") private var clickModifier = 0xE3
    var pickFiles: () -> Void
    var pickPhotos: () -> Void
    var onEnd: () -> Void

    var body: some View {
        switch part {
        case .keys:
            specialKeys
        case .bar:
            if expanded {
                bar { grip; keyboardButton; clickModifierButton; controls }
            } else {
                bar { collapseButton }
            }
        }
    }

    /// A hint that the bar moves (the whole bar drags, not just this).
    private var grip: some View {
        Capsule().fill(Theme.textTertiary).frame(width: 4, height: 18)
            .padding(.leading, 4)
            .accessibilityHidden(true)
    }

    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .padding(6)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
    }

    private var keyboardButton: some View {
        tool(keyboardUp ? "keyboard.chevron.compact.down" : "keyboard", "Keyboard", on: keyboardUp) { keyboardUp.toggle() }
    }

    static let modifierKeys: [(label: String, usage: UInt32)] = [("⌘", 0xE3), ("⌥", 0xE2), ("⌃", 0xE0), ("⇧", 0xE1)]

    private var clickModifierButton: some View {
        let usage = Self.names[UInt32(clickModifier)] == nil ? 0xE3 : UInt32(clickModifier)
        let label = Self.modifierKeys.first { $0.usage == usage }?.label ?? "⌘"
        return modifier(label, usage)
            .contextMenu {
                Picker("Modifier for clicks", selection: $clickModifier) {
                    ForEach(Self.modifierKeys, id: \.usage) { k in
                        Text("\(k.label) \(Self.names[k.usage] ?? "")").tag(Int(k.usage))
                    }
                }
            }
    }

    private var collapseButton: some View {
        tool(expanded ? "chevron.down" : "chevron.up", expanded ? "Hide toolbar" : "Show toolbar") {
            withAnimation(.spring(duration: 0.25)) { expanded.toggle() }
        }
    }

    @ViewBuilder private var controls: some View {
        let mode = TrackpadInterpreter.Mode(rawValue: inputMode) ?? .trackpad
        // Cycles trackpad -> touch -> pan. The label names the current mode.
        tool(Self.icon(for: mode), Self.title(for: mode), on: mode == .pan) {
            inputMode = mode.next.rawValue
            UISelectionFeedbackGenerator().selectionChanged()
        }
        if model.hostFeatures.files {
            FilesMenu(model: model, pickFiles: pickFiles, pickPhotos: pickPhotos).equatable()
        }
        SessionOptionsMenu(model: model, showHUD: $showHUD).equatable()
        Button(action: onEnd) {
            Text("End").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 12).frame(height: 36)
                .background(Theme.danger, in: Capsule())
        }
        .accessibilityLabel("End session")
        collapseButton
    }

    private var specialKeys: some View {
        HStack(spacing: 6) {
            // Pinned: the modifiers stay put while the keys scroll.
            ForEach(Self.modifierKeys, id: \.usage) { k in stripModifier(k.label, k.usage) }
            Rectangle().fill(Theme.textPrimary.opacity(0.2)).frame(width: 1, height: 22)
            pasteKey
            specialKeyScroller
        }
        .padding(.leading, 10)
        .frame(height: Self.keysHeight)
    }

    private var specialKeyScroller: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                key("esc", 0x29); key("tab", 0x2B); key("←", 0x50); key("↑", 0x52); key("↓", 0x51); key("→", 0x4F)
                key("del", 0x4C); key("home", 0x4A); key("end", 0x4D); key("pgup", 0x4B); key("pgdn", 0x4E)
                ForEach(1...12, id: \.self) { n in key("F\(n)", 0x3A + UInt32(n - 1)) }
            }
            .padding(.trailing, 10)
        }
    }

    /// Types what is copied on this iPhone into the Mac's focused app. The system paste
    /// button reads the clipboard without iOS asking "Allow Paste?" each time, and is
    /// dimmed when nothing is copied. Touch and hold: put it on the Mac's clipboard instead
    /// (that read goes through iOS's paste prompt, unless allowed in Settings).
    private var pasteKey: some View {
        PasteButton(payloadType: String.self) { strings in
            let text = strings.joined(separator: "\n")
            DispatchQueue.main.async { model.paste(text) }
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .tint(Theme.surfaceRaised)
        .foregroundStyle(Theme.textPrimary)
        .controlSize(.small)
        .accessibilityIdentifier("paste-key")
        .contextMenu {
            Button { model.sendClipboard() } label: { Label("Copy to the Mac's Clipboard", systemImage: "doc.on.clipboard") }
        }
    }

    /// A modifier styled like the keys beside it.
    private func stripModifier(_ label: String, _ usage: UInt32) -> some View {
        let state = model.sticky.state(usage)
        return Button {
            model.sticky.tap(usage)
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Text(label).font(.system(size: 15, weight: .medium))
                .frame(width: 36, height: 32)
                .foregroundStyle(state == .off ? Theme.textPrimary : Theme.ink)
                .background(state == .off ? Theme.surfaceRaised : Theme.accent.opacity(state == .locked ? 1 : 0.7),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(state == .locked ? Theme.textPrimary : .clear, lineWidth: 1.5))
        }
        .accessibilityLabel(Self.names[usage] ?? label)
        .accessibilityValue(state == .off ? "off" : state == .locked ? "locked" : "on for next key")
    }

    private func key(_ label: String, _ usage: UInt32) -> some View {
        Button { model.tapKey(usage: usage) } label: {
            Text(label).font(Theme.mono(13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 10).frame(height: 32)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func modifier(_ label: String, _ usage: UInt32) -> some View {
        let state = model.sticky.state(usage)
        return Button {
            model.sticky.tap(usage)
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Text(label).font(.system(size: 17, weight: .medium))
                .frame(width: 36, height: 36)
                .foregroundStyle(state == .off ? Theme.textPrimary : Theme.ink)
                .background(state == .off ? Color.clear : Theme.accent.opacity(state == .locked ? 1 : 0.7), in: Circle())
                .overlay(Circle().strokeBorder(state == .locked ? Theme.textPrimary : .clear, lineWidth: 1.5))
        }
        .accessibilityLabel(Self.names[usage] ?? label)
        .accessibilityValue(state == .off ? "off" : state == .locked ? "locked" : "on for next key")
    }

    static let names: [UInt32: String] = [0xE3: "Command", 0xE2: "Option", 0xE0: "Control", 0xE1: "Shift"]

    private func tool(_ symbol: String, _ label: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(symbol, on: on) }.accessibilityLabel(label)
    }

    private func icon(_ symbol: String, on: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .medium))
            .frame(width: 36, height: 36)
            .foregroundStyle(on ? Theme.ink : Theme.textPrimary)
            .background(on ? Theme.accent : Color.clear, in: Circle())
    }
}

/// While the Mac shows its lock screen. Typing the password with the keyboard works too;
/// this types a saved one after Face ID, or asks for it in a secure field, then presses
/// Return. Long-press to type it by hand when one is saved.
struct LockedPill: View {
    @ObservedObject var unlock: UnlockController
    var willAct: () -> Void

    var body: some View {
        Button {
            willAct()
            unlock.unlockTapped()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: unlock.isSaved ? (SavedMacPasswords.biometryName == "Touch ID" ? "touchid" : "faceid") : "lock.fill")
                Text(unlock.isSaved ? "Mac is locked · Unlock with \(SavedMacPasswords.biometryName ?? "Passcode")" : "Mac is locked · Unlock")
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12).frame(height: 30)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .disabled(unlock.busy)
        .contextMenu {
            if unlock.isSaved {
                Button("Type Password…", systemImage: "keyboard") { willAct(); unlock.ask(nil) }
                Button("Forget Saved Password", systemImage: "trash", role: .destructive) { unlock.forgetSaved() }
            }
        }
        .accessibilityLabel(unlock.isSaved ? "The Mac is locked. Unlock with the saved password" : "The Mac is locked. Unlock")
        .accessibilityIdentifier("unlock-mac")
        .padding(.top, 6)
    }
}

#if DEBUG
/// `-FarhandDemoUnlock`: a made-up Mac whose session never starts, showing the pill and
/// the prompt.
/// `-FarhandDemoSession`: the session bar over an empty stage (no connection), to try
/// moving it and for screenshots.
struct DemoSessionView: View {
    @StateObject private var model = RemoteSessionModel(
        host: TrustedPeer(deviceID: String(repeating: "0", count: 32), ed25519: Data(count: 32), x25519: Data(count: 32),
                          name: "Studio Mac", platform: FHPlatform.macos.rawValue),
        makeSession: { fatalError("demo only") })
    @State private var expanded = true
    @State private var keyboardUp = false
    @State private var inputMode = TrackpadInterpreter.Mode.trackpad.rawValue
    @State private var showHUD = false

    var body: some View {
        ZStack {
            Theme.stage.ignoresSafeArea()
            SessionBarLayer(keyboardUp: keyboardUp) { part in
                SessionToolbar(model: model, part: part, expanded: $expanded, keyboardUp: $keyboardUp,
                               inputMode: $inputMode, showHUD: $showHUD, pickFiles: {}, pickPhotos: {}) {}
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .accessibilityIdentifier("demo-session")
    }
}

struct DemoUnlockView: View {
    @StateObject private var model = RemoteSessionModel(
        host: TrustedPeer(deviceID: String(repeating: "0", count: 32), ed25519: Data(count: 32), x25519: Data(count: 32),
                          name: "Studio Mac", platform: FHPlatform.macos.rawValue),
        makeSession: { fatalError("demo only") })

    var body: some View {
        ZStack(alignment: .top) {
            Theme.stage.ignoresSafeArea()
            LockedPill(unlock: model.unlocker) {}
        }
        .preferredColorScheme(.dark)
        .unlockSheet(model.unlocker)
        .onAppear { model.unlocker.ask(nil) }
    }
}
#endif

/// The bar, movable anywhere above the keys strip, and the strip on top of the keyboard.
struct SessionBarLayer<Bar: View>: View {
    var keyboardUp: Bool
    @ViewBuilder var toolbar: (SessionToolbar.Part) -> Bar

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                FloatingBar(container: geo.size) { toolbar(.bar) }
            }
            if keyboardUp { toolbar(.keys).padding(.bottom, 6) }
        }
    }
}

/// Lets the session bar be dragged anywhere in `container`, expanded or collapsed.
///
/// Light by design: while dragging only this view changes (a local offset, no model or
/// storage writes); the place is saved once on release, as fractions of the free room
/// (`FloatingPlacement`), so rotation, the keyboard and the bar changing width keep it on
/// screen. A release near the centre line or the bottom snaps there. Buttons still take
/// plain taps: the drag starts only after the finger moves, and then wins over the button
/// under it, so letting go never presses it.
struct FloatingBar<Content: View>: View {
    let container: CGSize
    @ViewBuilder var content: Content

    @AppStorage("session.toolbarPlacement") private var stored = FloatingPlacement.standard.stored
    @State private var size: CGSize = .zero
    @State private var offset: CGSize = .zero
    @GestureState private var dragging = false

    var body: some View {
        let base = FloatingPlacement(stored: stored).center(in: container, item: size)
        let at = FloatingPlacement.clamp(CGPoint(x: base.x + offset.width, y: base.y + offset.height),
                                         container: container, item: size)
        // Narrower than the bar (iPad Split View, Slide Over): shrink it to fit.
        let room = container.width - 2 * FloatingPlacement.margin
        let fit = size.width > room && room > 0 ? room / size.width : 1
        content
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { resized(to: $0) }
            .scaleEffect(fit * (dragging ? 1.04 : 1))
            .shadow(color: .black.opacity(dragging ? 0.35 : 0), radius: 12, y: 4)
            .animation(.easeOut(duration: 0.15), value: dragging)
            .position(at)
            // Hidden until measured, so it never flashes in the wrong place.
            .opacity(size == .zero ? 0 : 1)
            .highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { offset = $0.translation }
            )
            // Ended or cancelled alike: settle where it was let go.
            .onChange(of: dragging) { _, now in
                if now { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6) } else { settle(from: at) }
            }
            .accessibilityAction(named: "Move Toolbar to Top") { move(to: FloatingPlacement(x: 0.5, y: 0)) }
            .accessibilityAction(named: "Move Toolbar to Bottom") { move(to: .standard) }
    }

    /// Collapsing or expanding keeps the chevron under the finger (unless centred).
    private func resized(to new: CGSize) {
        let old = size
        size = new
        guard old != .zero, old.width != new.width else { return }
        let kept = FloatingPlacement(stored: stored).keepingTrailingEdge(container: container, from: old, to: new)
        if kept.stored != stored { stored = kept.stored }
    }

    private func settle(from point: CGPoint) {
        let placed = FloatingPlacement.released(at: point, container: container, item: size)
        if placed.x == 0.5 || placed.y == 1 { UISelectionFeedbackGenerator().selectionChanged() }
        move(to: placed)
    }

    private func move(to placed: FloatingPlacement) {
        withAnimation(.spring(duration: 0.3, bounce: 0.15)) {
            stored = placed.stored
            offset = .zero
        }
    }
}

