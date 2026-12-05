import CoreGraphics
import Foundation
import QuartzCore
import os

/// Watches this Mac's own keyboard, mouse and trackpad while a session runs: input that
/// Farhand didn't inject for the device in control (`InjectedInput`). It tells whether
/// someone was at the Mac (`DisplayStateRestorer` then leaves the display alone), and it
/// can hold that input back while the privacy screen covers the Mac (`blocking`).
///
/// One event tap at the session level, on its own thread, so a busy main thread never
/// slows the Mac's own input. Creating it needs Accessibility, like all of hosting. It
/// fails open: macOS turns a tap off that answers too slowly, and the tap goes away with
/// the app, so a stuck or crashed Farhand never leaves the Mac without its keyboard.
public final class LocalInputMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var thread: Thread?
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var _blocking = false
    private var _lastLocal: CFTimeInterval?
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "local-input")

    public init() {}

    /// Hold back the Mac's own keyboard and mouse (the privacy screen's input lock).
    /// ⌃⌥⌘ chords, modifier changes, key-ups and button-ups always get through, so the
    /// emergency shortcut works and nothing is left held down.
    public var blocking: Bool {
        get { lock.withLock { _blocking } }
        set { lock.withLock { _blocking = newValue } }
    }

    /// The tap is installed.
    public var isRunning: Bool { lock.withLock { tap != nil } }

    /// Whether someone used this Mac's own input since `time` (CACurrentMediaTime).
    public func localInput(since time: CFTimeInterval) -> Bool {
        lock.withLock { (_lastLocal ?? -.infinity) >= time }
    }

    private var users = 0

    /// Someone needs the tap (the restorer for a session, the privacy screen's input lock):
    /// installed by the first, removed after the last `release`.
    public func acquire() {
        let first = lock.withLock { users += 1; return users == 1 }
        if first { start() }
    }

    public func release() {
        let last = lock.withLock { () -> Bool in
            guard users > 0 else { return false }
            users -= 1
            return users == 0
        }
        if last { stop() }
    }

    /// Installs the tap (no-op when it runs). False when macOS refused it.
    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            self?.runTap(ready)
        }
        t.name = "farhand.local-input"
        t.qualityOfService = .userInteractive
        lock.withLock { thread = t }
        t.start()
        _ = ready.wait(timeout: .now() + 2)
        return isRunning
    }

    /// Removes the tap and stops blocking.
    func stop() {
        let (rl, port): (CFRunLoop?, CFMachPort?) = lock.withLock {
            _blocking = false
            defer { runLoop = nil; tap = nil; thread = nil }
            return (runLoop, tap)
        }
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let rl { CFRunLoopStop(rl) }
    }

    private func runTap(_ ready: DispatchSemaphore) {
        let mask = Self.eventMask
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: localInputTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log.error("event tap refused (Accessibility?)")
            ready.signal()
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        let rl = CFRunLoopGetCurrent()
        CFRunLoopAddSource(rl, source, .commonModes)
        lock.withLock { tap = port; runLoop = rl }
        ready.signal()
        CFRunLoopRun()
        CFRunLoopRemoveSource(rl, source, .commonModes)
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS turned the tap off (too slow): turn it back on, losing nothing but time.
            if let port = lock.withLock({ tap }) { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let d = Self.decide(type: type, flags: event.flags, injected: InjectedInput.isInjected(event), blocking: blocking)
        if d.local { lock.withLock { _lastLocal = CACurrentMediaTime() } }
        return d.pass ? Unmanaged.passUnretained(event) : nil
    }

    static let eventMask: CGEventMask = {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
                                    .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    }()

    /// The emergency shortcut's modifiers (⌃⌥⌘): any key with all three passes.
    static let emergencyFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]

    /// What one event means: whether it is the Mac's own input (`local`) and whether it
    /// goes on to the apps (`pass`). Injected events are never local and always pass.
    static func decide(type: CGEventType, flags: CGEventFlags, injected: Bool, blocking: Bool) -> (local: Bool, pass: Bool) {
        if injected { return (false, true) }
        guard blocking else { return (true, true) }
        switch type {
        case .flagsChanged, .keyUp, .leftMouseUp, .rightMouseUp, .otherMouseUp:
            return (true, true)
        case .keyDown:
            return (true, flags.isSuperset(of: emergencyFlags))
        default:
            return (true, false)
        }
    }
}

private func localInputTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                   info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    return Unmanaged<LocalInputMonitor>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
}
