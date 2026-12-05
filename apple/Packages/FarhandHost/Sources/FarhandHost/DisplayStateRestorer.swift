import CoreGraphics
import Foundation
import QuartzCore
import os

/// Puts the Mac back as a screen session found it ("Put the Mac back as it was when a
/// session ends", on by default). A session wakes the display and keeps it on, and the
/// person in control may unlock the Mac (Unlock button). When the session ends:
///
/// - **It was locked and is unlocked now:** lock it again, at once.
/// - **Its display was asleep:** turn the display off again after a short grace period,
///   so a quick reconnect doesn't make it flicker.
///
/// Neither happens when someone used the Mac's own keyboard, mouse or trackpad during the
/// session or the grace period (`LocalInputMonitor`): they are at the Mac, and it is
/// theirs. A new session within the grace period carries the first one's snapshot on, so
/// the state that counts is the one before the first session.
final class DisplayStateRestorer: @unchecked Sendable {
    struct Snapshot: Equatable {
        var displayAsleep: Bool
        var locked: Bool
    }

    /// What the restorer reads and does; tests replace it.
    struct Environment: @unchecked Sendable {
        var displayAsleep: () -> Bool
        var locked: () -> Bool
        /// Locks the screen now.
        var lockNow: () -> Void
        /// Turns the display off now.
        var displayOff: () -> Void
        /// Whether someone used this Mac's own input since that moment.
        var localInputSince: (CFTimeInterval) -> Bool
        /// Starts (true) or stops (false) watching the Mac's own input.
        var watchLocalInput: (Bool) -> Void
        var now: () -> CFTimeInterval
        var after: (TimeInterval, DispatchQueue, @escaping @Sendable () -> Void) -> Void
    }

    enum State: Equatable {
        case idle
        case active(Snapshot, since: CFTimeInterval)
        case pending(Snapshot, since: CFTimeInterval, token: UInt64)
    }

    /// How long after a session ends the display is turned off again.
    static let grace: TimeInterval = 5

    /// The owner's setting, read when a session starts and when it ends. Off until the app
    /// sets it, so tests that capture this Mac's screen never lock it or turn it off.
    var enabled: () -> Bool {
        get { enabledLock.withLock { _enabled } }
        set { enabledLock.withLock { _enabled = newValue } }
    }
    private var _enabled: () -> Bool = { false }
    private let enabledLock = NSLock()
    private let env: Environment
    private let queue = DispatchQueue(label: "farhand.display-restore")
    private var state: State = .idle
    private var token: UInt64 = 0
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "display-restore")

    init(env: Environment) {
        self.env = env
    }

    var currentState: State { queue.sync { state } }

    /// Call before the session wakes the display.
    func sessionStarting() {
        queue.sync {
            switch state {
            case .idle:
                guard enabled() else { return }
                let snap = Snapshot(displayAsleep: env.displayAsleep(), locked: env.locked())
                state = .active(snap, since: env.now())
                env.watchLocalInput(true)
                log.info("session start: display asleep \(snap.displayAsleep), locked \(snap.locked)")
            case .pending(let snap, let since, _):
                // Back within the grace period: the first session's "before" still counts.
                token &+= 1
                state = .active(snap, since: since)
            case .active:
                break
            }
        }
    }

    /// Call when the session's capture is stopped for good.
    func sessionEnded() {
        queue.sync {
            guard case .active(let snap, let since) = state else { return }
            guard enabled(), snap.displayAsleep || snap.locked else { return finishLocked("nothing to restore") }
            if env.localInputSince(since) { return finishLocked("someone used this Mac; left as it is") }
            if snap.locked && !env.locked() {
                env.lockNow()
                log.info("locked again")
            }
            guard snap.displayAsleep else { return finishLocked("restored") }
            token &+= 1
            let t = token
            state = .pending(snap, since: since, token: t)
            env.after(Self.grace, queue) { [weak self] in self?.graceEnded(t) }
        }
    }

    private func graceEnded(_ t: UInt64) {
        guard case .pending(_, let since, let pending) = state, pending == t else { return }
        if env.localInputSince(since) { return finishLocked("someone used this Mac; display left on") }
        env.displayOff()
        finishLocked("display off again")
    }

    private func finishLocked(_ why: String) {
        state = .idle
        env.watchLocalInput(false)
        log.info("session end: \(why, privacy: .public)")
    }
}

extension DisplayStateRestorer.Environment {
    /// The real Mac.
    static func system(monitor: LocalInputMonitor) -> Self {
        Self(
            displayAsleep: { CGDisplayIsAsleep(CGMainDisplayID()) != 0 },
            locked: { DisplayPower.screenLocked() },
            lockNow: { DisplayPower.lockScreen() },
            displayOff: { DisplayPower.displayOff() },
            localInputSince: { monitor.localInput(since: $0) },
            watchLocalInput: { on in if on { monitor.acquire() } else { monitor.release() } },
            now: { CACurrentMediaTime() },
            after: { delay, queue, work in queue.asyncAfter(deadline: .now() + delay, execute: work) }
        )
    }
}

extension DisplayPower {
    /// Locks the screen now, like Lock Screen in the Apple menu: the login framework's
    /// `SACLockScreenImmediate` (private, no public API exists; checked on macOS 27.2,
    /// 2026-12-05). Without it, turns the display off, which locks when the Mac asks for
    /// the password right after the display sleeps (the default).
    static func lockScreen() {
        typealias Lock = @convention(c) () -> Int32
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            _ = unsafeBitCast(sym, to: Lock.self)()
            return
        }
        displayOff()
    }

    /// Turns the displays off now (`pmset displaysleepnow`; needs no administrator rights).
    /// Any input wakes them again, as after the Mac's own display sleep.
    static func displayOff() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            Logger(subsystem: "ai.pmnotes.farhand", category: "display-restore").error("pmset: \(error.localizedDescription, privacy: .public)")
        }
    }
}
