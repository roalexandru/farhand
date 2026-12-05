import AppKit
import CoreGraphics
import FarhandCore
import Foundation

/// The mark on every event Farhand synthesizes for a remote device (security review S2).
/// Farhand's own security UI (the pairing window, the "being controlled" pill, pair and
/// revoke in Settings) ignores marked events, so the device in control can't operate
/// them: only someone at this Mac can. It rides in the event's source user data, which
/// AppKit hands on with the event (`NSEvent.cgEvent`).
public enum InjectedInput {
    /// "Farhand" in ASCII.
    public static let tag: Int64 = 0x46_61_72_68_61_6E_64

    public static func mark(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: tag)
    }

    public static func isInjected(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == tag
    }

    /// False for nil and for events that aren't backed by a CGEvent (made by AppKit itself).
    public static func isInjected(_ event: NSEvent?) -> Bool {
        event?.cgEvent.map(isInjected) ?? false
    }
}

/// Where synthesized events go. The real one posts to the HID event tap;
/// tests record them.
public protocol EventSink: AnyObject {
    func post(_ event: CGEvent)
}

public final class SystemEventSink: EventSink {
    public init() {}
    public func post(_ event: CGEvent) { event.post(tap: .cghidEventTap) }
}

/// Turns Farhand input messages into CGEvents on the captured display.
/// Keeps track of held keys/buttons so `releaseAll` (session end, hotkey)
/// never leaves a stuck modifier on the host.
public final class InputInjector: @unchecked Sendable {
    public let sink: EventSink
    /// Global display bounds in points (top-left origin), the area normalized coordinates map to.
    public var displayBounds: CGRect
    private let source: CGEventSource?
    private let lock = NSLock()

    private var heldKeys = Set<UInt32>()        // HID usages after swap, as injected
    private var heldButtons = Set<Int>()         // FHMouseButton raw values
    private var lastPoint: CGPoint
    private var lastClick: [Int: UInt32] = [:]
    /// Last point we moved the cursor to (global points), to tell our moves from the local user's.
    public private(set) var lastInjectedPoint: CGPoint?
    /// ⌘⌥Esc: macOS ignores it when synthesized, so the host opens Force Quit itself
    /// (see `ForceQuitPanel`). Runs off the caller's thread. Tests replace it.
    public var openForceQuit: () -> Void = { DispatchQueue.global(qos: .userInitiated).async { ForceQuitPanel.open() } }

    public init(sink: EventSink = SystemEventSink(), displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())) {
        self.sink = sink
        self.displayBounds = displayBounds
        self.lastPoint = CGPoint(x: displayBounds.midX, y: displayBounds.midY)
        source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        source?.userData = InjectedInput.tag
    }

    /// Every event leaves through here, marked as injected (the source carries the mark
    /// too; this covers an event made without a source).
    private func post(_ event: CGEvent) {
        InjectedInput.mark(event)
        sink.post(event)
    }

    /// An Unlock message: types `password` and Return, only while `locked()` says the lock
    /// screen is showing. It is asked under the injector's lock right before the first
    /// character and again before Return, so the password is never typed into an app and
    /// never submitted anywhere but the lock screen (S4). Returns whether it was typed.
    @discardableResult
    public func typeUnlock(password: String, locked: () -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard locked() else { return false }
        // One character per event pair: a secure field takes them one by one.
        for ch in password.prefix(ChannelLimits.maxUnlockUTF16) { text(String(ch)) }
        guard locked() else { return false }
        for down in [true, false] {
            var k = FHKeyEvent()
            k.usage = 0x28
            k.down = down
            key(k, swap: false)
        }
        return true
    }

    // MARK: - entry point

    public func handle(_ message: FHChannelMessage, options: FHSessionOptions) {
        lock.lock()
        defer { lock.unlock() }
        switch message.kind {
        case .pointerMove(let m)?: move(to: point(m.x, m.y))
        case .pointerButton(let b)?: button(b)
        case .scroll(let s)?: scroll(s)
        case .key(let k)?: key(k, swap: options.swapCtrlCmd)
        case .text(let t)?: text(t.text)
        case .releaseAll?: releaseAllLocked()
        case .clipboard(let c)?: setClipboard(c.text)
        default: break
        }
    }

    public func releaseAll() {
        lock.lock()
        defer { lock.unlock() }
        releaseAllLocked()
    }

    // MARK: - pointer

    func point(_ x: Float, _ y: Float) -> CGPoint {
        let nx = CGFloat(Channel.clamp01(x)), ny = CGFloat(Channel.clamp01(y))
        // Stay inside the display: maxX/maxY themselves belong to the next display.
        return CGPoint(x: min(displayBounds.minX + nx * displayBounds.width, displayBounds.maxX - 1),
                       y: min(displayBounds.minY + ny * displayBounds.height, displayBounds.maxY - 1))
    }

    private func move(to p: CGPoint) {
        lastPoint = p
        lastInjectedPoint = p
        let type: CGEventType
        let button: CGMouseButton
        if heldButtons.contains(FHMouseButton.left.rawValue) { type = .leftMouseDragged; button = .left }
        else if heldButtons.contains(FHMouseButton.right.rawValue) { type = .rightMouseDragged; button = .right }
        else if let other = heldButtons.first { type = .otherMouseDragged; button = CGMouseButton(rawValue: UInt32(clamping: other)) ?? .center }
        else { type = .mouseMoved; button = .left }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.flags = currentFlags
        post(e)
    }

    private func button(_ b: FHPointerButton) {
        let raw = b.button.rawValue
        let type: CGEventType
        let cgButton: CGMouseButton
        // Explicit mapping: an UNRECOGNIZED (possibly negative) value from the wire
        // is ignored instead of reaching a trapping UInt32 conversion (F-15).
        switch b.button {
        case .left: type = b.down ? .leftMouseDown : .leftMouseUp; cgButton = .left
        case .right: type = b.down ? .rightMouseDown : .rightMouseUp; cgButton = .right
        case .middle: type = b.down ? .otherMouseDown : .otherMouseUp; cgButton = .center
        case .back: type = b.down ? .otherMouseDown : .otherMouseUp; cgButton = CGMouseButton(rawValue: 3) ?? .center
        case .forward: type = b.down ? .otherMouseDown : .otherMouseUp; cgButton = CGMouseButton(rawValue: 4) ?? .center
        case .UNRECOGNIZED: return
        }
        let p = point(b.x, b.y)
        if p != lastPoint { move(to: p) }
        if b.down { heldButtons.insert(raw) } else {
            guard heldButtons.contains(raw) else { return } // ignore stray ups
            heldButtons.remove(raw)
        }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: cgButton) else { return }
        let count = Int64(max(1, min(b.clickCount, 3)))
        e.setIntegerValueField(.mouseEventClickState, value: count)
        e.flags = currentFlags
        lastClick[raw] = UInt32(count)
        post(e)
    }

    private func scroll(_ s: FHScroll) {
        // Protocol: +dy scrolls content down (see lower). CG wheel: negative = scroll down.
        guard s.dx.isFinite, s.dy.isFinite else { return }
        let dy = Self.wheelDelta(-s.dy), dx = Self.wheelDelta(-s.dx)
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.flags = currentFlags
        e.location = lastPoint
        switch s.phase {
        case .none:
            break
        case .momentum:
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2) // continue
        default:
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            let phase: Int64 = switch s.phase { case .began: 1; case .changed: 2; case .ended: 4; default: 0 }
            e.setIntegerValueField(CGEventField(rawValue: 99)!, value: phase) // kCGScrollWheelEventScrollPhase
        }
        post(e)
    }

    /// Non-trapping Float -> wheel delta: clamped to ChannelLimits.maxScrollDelta (F-15).
    static func wheelDelta(_ v: Float) -> Int32 {
        Int32(ChannelValidator.clampScroll(v).rounded())
    }

    // MARK: - keyboard

    private func key(_ k: FHKeyEvent, swap: Bool) {
        let usage = swap ? HID.swapCtrlCmd(k.usage) : k.usage
        guard let vk = HIDTable.usageToMacVK[usage] else { return }
        // Esc with exactly ⌘ and ⌥ held: open Force Quit instead (its key-up then
        // finds nothing held and is dropped too).
        if usage == 0x29, k.down, isForceQuitChord {
            openForceQuit()
            return
        }
        if k.down { heldKeys.insert(usage) } else {
            guard heldKeys.contains(usage) else { return }
            heldKeys.remove(usage)
        }
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(vk), keyDown: k.down) else { return }
        if HID.isModifier(usage) || usage == 0x39 {
            e.type = .flagsChanged
        }
        if k.repeat { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        e.flags = currentFlags.union(Self.keyFlags(usage))
        post(e)
    }

    /// Arrow/function keys carry these flags on real keyboards; some apps check them.
    static func keyFlags(_ usage: UInt32) -> CGEventFlags {
        switch usage {
        case 0x4F...0x52: [.maskNumericPad, .maskSecondaryFn]
        case 0x3A...0x45, 0x68...0x6F, 0x49...0x4E: .maskSecondaryFn
        case 0x54...0x63, 0x67: .maskNumericPad
        default: []
        }
    }

    /// ⌘ and ⌥ held (either side), and no ⌃ or ⇧.
    var isForceQuitChord: Bool {
        let cmd = heldKeys.contains(0xE3) || heldKeys.contains(0xE7)
        let opt = heldKeys.contains(0xE2) || heldKeys.contains(0xE6)
        let other = heldKeys.contains { [0xE0, 0xE4, 0xE1, 0xE5].contains($0) }
        return cmd && opt && !other
    }

    var currentFlags: CGEventFlags {
        var f: CGEventFlags = []
        for u in heldKeys {
            switch u {
            case 0xE0, 0xE4: f.insert(.maskControl)
            case 0xE1, 0xE5: f.insert(.maskShift)
            case 0xE2, 0xE6: f.insert(.maskAlternate)
            case 0xE3, 0xE7: f.insert(.maskCommand)
            default: break
            }
        }
        // Device-dependent side bits, as hardware sets them.
        let side: [UInt32: UInt64] = [0xE0: 0x1, 0xE1: 0x2, 0xE5: 0x4, 0xE3: 0x8, 0xE7: 0x10, 0xE2: 0x20, 0xE6: 0x40, 0xE4: 0x2000]
        var raw = f.rawValue
        for u in heldKeys { raw |= side[u] ?? 0 }
        return CGEventFlags(rawValue: raw)
    }

    private func text(_ s: String) {
        // Unicode text without key mapping; chunks of ≤ 20 UTF-16 units per event.
        // Bounded: each chunk is two synthetic events posted under the lock (F-29).
        let units = Array(s.utf16.prefix(ChannelLimits.maxTextUTF16))
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 20, units.count)])
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                chunk.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: $0.baseAddress) }
                post(e)
            }
            i += 20
        }
    }

    private func setClipboard(_ s: String) {
        guard ChannelLimits.clipboardFits(s) else { return }
        DispatchQueue.main.async {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
            HostClipboard.noteOwnWrite(.general)
        }
    }

    private func releaseAllLocked() {
        for u in heldKeys.filter({ !HID.isModifier($0) }) { key(Self.keyUp(u), swap: false) }
        for u in heldKeys { key(Self.keyUp(u), swap: false) }
        for raw in heldButtons {
            var b = FHPointerButton()
            b.button = FHMouseButton(rawValue: raw) ?? .left
            b.down = false
            b.x = Float((lastPoint.x - displayBounds.minX) / max(displayBounds.width, 1))
            b.y = Float((lastPoint.y - displayBounds.minY) / max(displayBounds.height, 1))
            button(b)
        }
    }

    static func keyUp(_ usage: UInt32) -> FHKeyEvent {
        var k = FHKeyEvent()
        k.usage = usage
        k.down = false
        return k
    }

    var heldKeysForTests: Set<UInt32> { lock.lock(); defer { lock.unlock() }; return heldKeys }
    var heldButtonsForTests: Set<Int> { lock.lock(); defer { lock.unlock() }; return heldButtons }
}
