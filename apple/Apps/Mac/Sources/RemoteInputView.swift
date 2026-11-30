import AppKit
import FarhandClient
import FarhandCore
import FarhandHost

/// Transparent view over the video that turns local mouse/keyboard into
/// remote input. Absolute pointer: the local cursor position is the remote one.
final class RemoteInputView: NSView {
    weak var model: RemoteSessionModel?
    /// Forward keyboard (on while the window is key, off after ⌃⌥⌘.).
    var captureKeyboard = true { didSet { if !captureKeyboard { model?.send([Channel.releaseAll]) } } }
    /// Also grab ⌘Tab / ⌘Space etc. with an event tap (needs Accessibility on this Mac).
    var passSystemShortcuts = false { didSet { updateTap() } }
    var onReleaseCapture: (() -> Void)?
    var onTapUnavailable: (() -> Void)?

    private var tap: KeyEventTap?
    private var tracking: NSTrackingArea?
    /// AppKit never delivers keyUp for a key pressed with ⌘ held (it is consumed as a key
    /// equivalent), so the remote Mac would see ⌘A's "A" go down and never come up. A local
    /// monitor catches those keyUps; keys still down when ⌘ is released are released too.
    private var keyUpMonitor: Any?
    private var commandChordKeys = Set<UInt16>()
    private var clipboardReported = false
    private var lastSyncedChangeCount = -1

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
        if keyUpMonitor == nil {
            keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] e in
                guard let self, e.window === self.window, e.modifierFlags.contains(.command),
                      self.captureKeyboard, !self.tapActive else { return e }
                self.forwardKey(keyCode: e.keyCode, down: false, flags: e.modifierFlags.rawValue, isRepeat: false)
                return nil
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged), name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged), name: NSWindow.didBecomeKeyNotification, object: window)
    }

    @objc private func windowKeyChanged(_ n: Notification) {
        if n.name == NSWindow.didResignKeyNotification {
            commandChordKeys.removeAll()
            model?.send([Channel.releaseAll])
        } else {
            syncClipboard()
        }
        updateTap()
    }

    // MARK: mouse

    private func local(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseMoved(with e: NSEvent) { model?.pointerMoved(toView: local(e)) }
    override func mouseDragged(with e: NSEvent) { model?.pointerMoved(toView: local(e)) }
    override func rightMouseDragged(with e: NSEvent) { model?.pointerMoved(toView: local(e)) }
    override func otherMouseDragged(with e: NSEvent) { model?.pointerMoved(toView: local(e)) }

    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); button(.left, true, e) }
    override func mouseUp(with e: NSEvent) { button(.left, false, e) }
    override func rightMouseDown(with e: NSEvent) { button(.right, true, e) }
    override func rightMouseUp(with e: NSEvent) { button(.right, false, e) }
    override func otherMouseDown(with e: NSEvent) { button(Self.other(e.buttonNumber), true, e) }
    override func otherMouseUp(with e: NSEvent) { button(Self.other(e.buttonNumber), false, e) }

    static func other(_ n: Int) -> FHMouseButton { n == 3 ? .back : n == 4 ? .forward : .middle }

    private func button(_ b: FHMouseButton, _ down: Bool, _ e: NSEvent) {
        guard let model else { return }
        let n = model.viewport.remotePoint(fromView: local(e))
        model.send([Channel.button(b, down: down, x: Float(n.x), y: Float(n.y), clickCount: UInt32(max(1, e.clickCount)))])
    }

    override func scrollWheel(with e: NSEvent) {
        guard let model else { return }
        let phase: FHScrollPhase
        if !e.momentumPhase.isEmpty {
            guard !e.momentumPhase.contains(.ended), !e.momentumPhase.contains(.cancelled) else { return }
            phase = .momentum
        } else if e.phase.contains(.began) { phase = .began }
        else if e.phase.contains(.ended) || e.phase.contains(.cancelled) { phase = .ended }
        else if e.phase.contains(.changed) { phase = .changed }
        else { phase = .none }
        // AppKit deltas: +y = see upper content. Protocol: +dy = see lower content.
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        model.send([Channel.scroll(dx: Float(-e.scrollingDeltaX * k), dy: Float(-e.scrollingDeltaY * k), phase: phase)])
    }

    // MARK: keyboard

    private var tapActive: Bool { tap?.isActive ?? false }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard captureKeyboard, window?.isKeyWindow == true else { return super.performKeyEquivalent(with: e) }
        if Self.isReleaseShortcut(keyCode: e.keyCode, flags: e.modifierFlags.rawValue) { releaseCapture(); return true }
        // ⌘Q/⌘W/⌘C… go to the remote Mac while captured.
        if !tapActive { forwardKey(keyCode: e.keyCode, down: true, flags: e.modifierFlags.rawValue, isRepeat: e.isARepeat) }
        return true
    }

    override func keyDown(with e: NSEvent) {
        guard captureKeyboard, !tapActive else { return }
        if Self.isReleaseShortcut(keyCode: e.keyCode, flags: e.modifierFlags.rawValue) { return releaseCapture() }
        forwardKey(keyCode: e.keyCode, down: true, flags: e.modifierFlags.rawValue, isRepeat: e.isARepeat)
    }

    override func keyUp(with e: NSEvent) {
        guard captureKeyboard, !tapActive else { return }
        forwardKey(keyCode: e.keyCode, down: false, flags: e.modifierFlags.rawValue, isRepeat: false)
    }

    override func flagsChanged(with e: NSEvent) {
        guard captureKeyboard, !tapActive else { return }
        let flags = e.modifierFlags.rawValue
        // ⌘ released with chord keys still down: release them first, with ⌘ still held.
        if !e.modifierFlags.contains(.command), !commandChordKeys.isEmpty {
            for key in commandChordKeys { forwardKey(keyCode: key, down: false, flags: flags | NSEvent.ModifierFlags.command.rawValue, isRepeat: false) }
        }
        forwardFlags(keyCode: e.keyCode, flags: flags)
    }

    func forwardKey(keyCode: UInt16, down: Bool, flags: UInt, isRepeat: Bool) {
        guard let usage = KeyMapping.usage(macKeyCode: keyCode) else { return }
        if down, flags & NSEvent.ModifierFlags.command.rawValue != 0 { commandChordKeys.insert(keyCode) }
        if !down { commandChordKeys.remove(keyCode) }
        model?.send([Channel.key(usage: usage, down: down, modifiers: KeyMapping.modifiers(macFlags: flags), isRepeat: isRepeat)])
    }

    func forwardFlags(keyCode: UInt16, flags: UInt) {
        guard let t = KeyMapping.modifierTransition(macKeyCode: keyCode, macFlags: flags) else { return }
        model?.send([Channel.key(usage: t.usage, down: t.down, modifiers: KeyMapping.modifiers(macFlags: flags))])
    }

    /// ⌃⌥⌘. releases keyboard capture (same chord ends a session on the host).
    static func isReleaseShortcut(keyCode: UInt16, flags: UInt) -> Bool {
        let need: UInt = (1 << 18) | (1 << 19) | (1 << 20)
        return keyCode == 0x2F && flags & need == need
    }

    private func releaseCapture() {
        captureKeyboard = false
        updateTap()
        onReleaseCapture?()
    }

    /// Shared clipboard, this Mac → host: what is copied here goes over when the remote
    /// window becomes key. Not when "Share Clipboard" is off, not the text the host itself
    /// sent (no ping-pong), not the same copy twice, and never password-manager items.
    private func syncClipboard() {
        let pb = NSPasteboard.general
        guard ClipboardSharing.enabled, pb.changeCount != lastSyncedChangeCount,
              pb.changeCount != LocalPasteboard.lastWrittenChangeCount else { return }
        lastSyncedChangeCount = pb.changeCount
        let types = Set((pb.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: ClipboardSharing.privateTypes),
              let s = pb.string(forType: .string), !s.isEmpty, ChannelLimits.clipboardFits(s) else { return }
        model?.send([Channel.clipboard(s)])
        // Counted once per window (one window = one session); never the text itself.
        if !clipboardReported {
            clipboardReported = true
            Telemetry.feature(.clipboardSync)
        }
    }

    // MARK: event tap

    private func updateTap() {
        let want = passSystemShortcuts && captureKeyboard && window?.isKeyWindow == true
        if want {
            if tap == nil {
                tap = KeyEventTap { [weak self] keyCode, type, flags, isRepeat in
                    self?.handleTapped(keyCode: keyCode, type: type, flags: flags, isRepeat: isRepeat) ?? false
                }
            }
            if tap?.start() == false {
                tap = nil
                onTapUnavailable?()
            }
        } else {
            tap?.stop()
        }
    }

    /// Returns true to swallow the event locally.
    private func handleTapped(keyCode: UInt16, type: CGEventType, flags: UInt, isRepeat: Bool) -> Bool {
        switch type {
        case .keyDown:
            if Self.isReleaseShortcut(keyCode: keyCode, flags: flags) {
                DispatchQueue.main.async { self.releaseCapture() }
                return true
            }
            forwardKey(keyCode: keyCode, down: true, flags: flags, isRepeat: isRepeat)
        case .keyUp:
            forwardKey(keyCode: keyCode, down: false, flags: flags, isRepeat: false)
        case .flagsChanged:
            forwardFlags(keyCode: keyCode, flags: flags)
        default:
            return false
        }
        return true
    }

    deinit {
        tap?.stop()
        if let keyUpMonitor { NSEvent.removeMonitor(keyUpMonitor) }
        NotificationCenter.default.removeObserver(self)
    }
}

/// Session-wide keyboard tap so ⌘Tab, ⌘Space and friends reach the remote Mac.
final class KeyEventTap {
    typealias Handler = (UInt16, CGEventType, UInt, Bool) -> Bool
    private let handler: Handler
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private(set) var isActive = false

    init(handler: @escaping Handler) { self.handler = handler }

    func start() -> Bool {
        if isActive { return true }
        if port == nil {
            let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
            let me = Unmanaged.passUnretained(self).toOpaque()
            guard let p = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                            eventsOfInterest: CGEventMask(mask), callback: { _, type, event, user in
                guard let user else { return Unmanaged.passUnretained(event) }
                let this = Unmanaged<KeyEventTap>.fromOpaque(user).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let port = this.port { CGEvent.tapEnable(tap: port, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                let rep = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                return this.handler(code, type, UInt(event.flags.rawValue), rep) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: me) else { return false }
            port = p
            source = CFMachPortCreateRunLoopSource(nil, p, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let port { CGEvent.tapEnable(tap: port, enable: true) }
        isActive = true
        return true
    }

    func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        isActive = false
    }

    deinit {
        stop()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
    }
}
