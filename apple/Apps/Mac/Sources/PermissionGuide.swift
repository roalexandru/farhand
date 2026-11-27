import AppKit
import ScreenCaptureKit
import FarhandClient
import FarhandHost
import SwiftUI

/// Guided permission granting: opens the right System Settings pane and docks a
/// small floating card beside the Settings window. The card says what to switch
/// on, offers a draggable Farhand icon for when the app isn't listed, watches the
/// grant live and moves on by itself. Written in-house; no third-party code.
@MainActor
final class PermissionGuide: ObservableObject {
    static let shared = PermissionGuide()

    enum Kind: Equatable {
        case screenRecording, accessibility

        var title: String { self == .screenRecording ? "Screen Recording" : "Accessibility" }
        var purpose: String {
            self == .screenRecording
                ? "So your devices can see this screen."
                : "So your devices can move the pointer and type."
        }
        var url: URL { self == .screenRecording ? Permissions.screenRecordingURL : Permissions.accessibilityURL }
    }

    enum Phase: Equatable { case waiting, granted, needsRelaunch }

    @Published private(set) var kind: Kind = .screenRecording
    @Published private(set) var phase: Phase = .waiting
    @Published private(set) var stepIndex = 0
    @Published private(set) var stepCount = 1
    /// Shown after a while without a grant: the usual cause is a stale entry
    /// left by an older build of Farhand, which looks on but isn't.
    @Published private(set) var showStaleHint = false

    private var queue: [Kind] = []
    private var panel: NSPanel?
    private var timer: Timer?
    private var startedAt = Date()
    private var advanceWork: DispatchWorkItem?

    var isActive: Bool { panel != nil }

    // MARK: status

    static func isGranted(_ kind: Kind) -> Bool {
        switch kind {
        case .accessibility: return AXIsProcessTrusted()
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        }
    }

    /// macOS only tells the preflight API about a new Screen Recording grant after
    /// a relaunch. Window titles of other apps become readable the moment the
    /// grant lands, so they serve as a live signal.
    static func screenRecordingGrantedLive() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        let ignored: Set<String> = ["Window Server", "Dock", "Control Center", "SystemUIServer"]
        return list.contains { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let owner = w[kCGWindowOwnerName as String] as? String, !ignored.contains(owner),
                  let name = w[kCGWindowName as String] as? String else { return false }
            return !name.isEmpty
        }
    }

    /// The permissions still to grant, in the order the guide walks them.
    static func missing() -> [Kind] {
        var out: [Kind] = []
        if !CGPreflightScreenCaptureAccess() { out.append(.screenRecording) }
        if !AXIsProcessTrusted() { out.append(.accessibility) }
        return out
    }

    // MARK: flow

    /// Walks every missing permission, one pane at a time.
    func startAll() { start(Self.missing()) }

    func start(_ kinds: [Kind]) {
        queue = kinds
        stepCount = max(kinds.count, 1)
        stepIndex = 0
        guard let first = kinds.first else { stop(); return }
        show(first)
    }

    func stop() {
        advanceWork?.cancel()
        timer?.invalidate(); timer = nil
        panel?.orderOut(nil); panel = nil
        queue = []
    }

    private func show(_ next: Kind) {
        kind = next
        phase = .waiting
        showStaleHint = false
        startedAt = Date()
        // Asking once is what puts Farhand in the Settings list; the guide then
        // only needs the user to flip its switch.
        switch next {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            // A real ScreenCaptureKit query is what reliably makes macOS list the app.
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { _, _ in }
        case .accessibility: _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        NSWorkspace.shared.open(next.url)
        if panel == nil { makePanel() }
        position(animated: false)
        panel?.orderFrontRegardless()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        position(animated: true)
        guard phase == .waiting else { return }
        let granted = kind == .screenRecording ? Self.screenRecordingGrantedLive() : AXIsProcessTrusted()
        if granted {
            // A live-detected Screen Recording grant still needs a fresh process.
            phase = (kind == .screenRecording && !CGPreflightScreenCaptureAccess()) ? .needsRelaunch : .granted
            AppServices.shared.host.refreshPermissions()
            if phase == .granted { scheduleAdvance() }
        } else if !showStaleHint, Date().timeIntervalSince(startedAt) > 20 {
            withAnimation(.easeOut(duration: 0.25)) { showStaleHint = true }
        }
    }

    private func scheduleAdvance() {
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.advance() } }
        advanceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }

    /// Moves to the next permission, or finishes and brings Farhand back.
    func advance() {
        if !queue.isEmpty { queue.removeFirst() }
        queue.removeAll { Self.isGranted($0) }
        if let next = queue.first {
            stepIndex = min(stepIndex + 1, stepCount - 1)
            show(next)
        } else {
            stop()
            NSApp.activate(ignoringOtherApps: true)
            OpenWindowBridge.request("onboarding")
        }
    }

    /// Screen Recording grants reach a new process only. Remember where we
    /// were so the relaunched app picks the guide back up.
    func relaunch() {
        let rest = queue.dropFirst()
        UserDefaults.standard.set(rest.contains(.accessibility), forKey: "guide.resumeAccessibility")
        OnboardingView.relaunch()
    }

    /// Called at launch: continues a guide interrupted by the relaunch.
    func resumeIfNeeded() {
        guard UserDefaults.standard.bool(forKey: "guide.resumeAccessibility") else { return }
        UserDefaults.standard.removeObject(forKey: "guide.resumeAccessibility")
        if !AXIsProcessTrusted() { start([.accessibility]) }
    }

    // MARK: panel

    private func makePanel() {
        let p = GuidePanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300),
                        styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: PermissionGuideCard(guide: self))
        hosting.sizingOptions = [.preferredContentSize]
        p.contentView = hosting
        panel = p
    }

    /// Docks the card to the right of System Settings (left if there's no room),
    /// top-aligned; centred on screen until Settings has a window.
    private func position(animated: Bool) {
        guard let panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let size = panel.frame.size
        var origin: NSPoint
        if let s = Self.settingsWindowFrame() {
            let gap: CGFloat = 12
            let visible = (NSScreen.screens.first { $0.frame.intersects(s) } ?? screen).visibleFrame
            let x = s.maxX + gap + size.width <= visible.maxX ? s.maxX + gap : max(visible.minX, s.minX - gap - size.width)
            origin = NSPoint(x: x, y: min(s.maxY - size.height, visible.maxY - size.height))
        } else {
            let v = screen.visibleFrame
            origin = NSPoint(x: v.midX - size.width / 2, y: v.midY - size.height / 2)
        }
        guard panel.frame.origin.distance(to: origin) > 1 else { return }
        panel.setFrameOrigin(origin)
        _ = animated
    }

    /// System Settings' main window in AppKit (bottom-left origin) coordinates.
    /// Owner names and bounds don't need Screen Recording.
    static func settingsWindowFrame() -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let owners: Set<String> = ["System Settings", "System Preferences"]
        let window = list.first { w in
            guard let owner = w[kCGWindowOwnerName as String] as? String, owners.contains(owner),
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (b["Width"] ?? 0) > 300 && (b["Height"] ?? 0) > 200
        }
        guard let dict = window?[kCGWindowBounds as String] as? NSDictionary,
              let cg = CGRect(dictionaryRepresentation: dict) else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: cg.minX, y: primaryHeight - cg.maxY, width: cg.width, height: cg.height)
    }
}

private extension NSPoint {
    func distance(to p: NSPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
}

// MARK: - Card

private struct PermissionGuideCard: View {
    @ObservedObject var guide: PermissionGuide

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            switch guide.phase {
            case .waiting: waiting
            case .granted: granted
            case .needsRelaunch: relaunch
            }
        }
        .padding(18)
        .frame(width: 320, alignment: .leading)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.stroke))
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.2), value: guide.phase)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 28, height: 28)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("Allow \(guide.kind.title)").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(guide.stepCount > 1 ? "Step \(guide.stepIndex + 1) of \(guide.stepCount)" : guide.kind.purpose)
                    .font(Theme.body(11)).foregroundStyle(Theme.textTertiary)
            }
            Spacer()
            Button { guide.stop() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 22, height: 22)
                    .background(Theme.surfaceRaised, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Close")
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(Theme.accent)
                Text("Switch on **Farhand** in the list.")
                    .font(Theme.body(13)).foregroundStyle(Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Not in the list? Drag it in:")
                    .font(Theme.body(11)).foregroundStyle(Theme.textTertiary)
                AppDragTile()
            }

            if guide.showStaleHint {
                Text("Switched on but still waiting? Select Farhand, remove it with −, then drag it back in.")
                    .font(Theme.body(11)).foregroundStyle(Theme.controlled.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
    }

    private var granted: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.accent)
            Text("\(guide.kind.title) is on.").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
        }
        .padding(.vertical, 4)
        .transition(.scale(scale: 0.9).combined(with: .opacity))
    }

    private var relaunch: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.accent)
                Text("Screen Recording is on.").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
            }
            Text("macOS applies it after Farhand reopens. It takes a second.")
                .font(Theme.body(12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Reopen Farhand") { guide.relaunch() }
                .buttonStyle(AccentButtonStyle())
        }
        .transition(.opacity)
    }
}

/// The app's icon as a drag source; dropping it on the Settings list adds Farhand.
private struct AppDragTile: View {
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                .resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("Farhand").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text("Drag into the list").font(Theme.body(11)).foregroundStyle(Theme.textTertiary)
            }
            Spacer()
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.surfaceRaised.opacity(hovering ? 1 : 0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(hovering ? Theme.accent.opacity(0.6) : Theme.stroke, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { GuidePanel.tileRect = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, r in GuidePanel.tileRect = r }
        })
    }
}

/// The guide's window. It starts the Farhand drag itself, before SwiftUI or
/// window-moving sees the mouse, and puts the real bundle URL on the pasteboard
/// (SwiftUI's onDrag hands over a copy in a cache folder instead).
final class GuidePanel: NSPanel, NSDraggingSource {
    /// The drag tile, in SwiftUI global (top-left origin) content coordinates.
    @MainActor static var tileRect: CGRect = .zero
    private var pressInTile: NSEvent?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where inTile(event):
            pressInTile = event          // swallow: no window move, no SwiftUI tap
            NSCursor.closedHand.set()
            return
        case .leftMouseDragged where pressInTile != nil:
            let down = pressInTile!
            pressInTile = nil
            startDrag(from: down)
            return
        case .leftMouseUp where pressInTile != nil:
            pressInTile = nil
            return
        default:
            super.sendEvent(event)
        }
    }

    private func inTile(_ event: NSEvent) -> Bool {
        guard let content = contentView else { return false }
        let p = event.locationInWindow
        return Self.tileRect.contains(CGPoint(x: p.x, y: content.bounds.height - p.y))
    }

    private func startDrag(from down: NSEvent) {
        guard let content = contentView else { return }
        let item = NSDraggingItem(pasteboardWriter: AppBundlePasteboardWriter())
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        let p = content.convert(down.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - 24, y: p.y - 24, width: 48, height: 48), contents: icon)
        content.beginDraggingSession(with: [item], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic, .private] : []
    }
}

/// Offers the bundle the way Finder does: a file URL plus the legacy filenames
/// list, which the System Settings privacy lists look for.
final class AppBundlePasteboardWriter: NSObject, NSPasteboardWriting {
    static let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    private let url = Bundle.main.bundleURL

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.fileURL, Self.filenames, .string]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        switch type {
        case .fileURL: return url.absoluteString
        case Self.filenames: return [url.path]
        case .string: return url.path
        default: return nil
        }
    }
}
