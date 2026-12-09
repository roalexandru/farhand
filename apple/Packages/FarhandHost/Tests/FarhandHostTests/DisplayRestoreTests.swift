import CoreGraphics
import FarhandCore
@testable import FarhandHost
import Foundation
import XCTest

/// A pretend Mac for `DisplayStateRestorer`: no display is turned off and nothing is
/// locked for real. Delayed work runs when the test calls `fire()`.
final class FakeMac: @unchecked Sendable {
    let lock = NSLock()
    var asleep = false
    var locked = false
    var clock: CFTimeInterval = 100
    var lastLocal: CFTimeInterval?
    var lockCalls = 0
    var offCalls = 0
    var watching = 0
    private var delayed: [(DispatchQueue, @Sendable () -> Void)] = []

    var env: DisplayStateRestorer.Environment {
        DisplayStateRestorer.Environment(
            displayAsleep: { self.lock.withLock { self.asleep } },
            locked: { self.lock.withLock { self.locked } },
            lockNow: { self.lock.withLock { self.lockCalls += 1; self.locked = true } },
            displayOff: { self.lock.withLock { self.offCalls += 1; self.asleep = true } },
            localInputSince: { t in self.lock.withLock { (self.lastLocal ?? -.infinity) >= t } },
            watchLocalInput: { on in self.lock.withLock { self.watching += on ? 1 : -1 } },
            now: { self.lock.withLock { self.clock } },
            after: { _, queue, work in self.lock.withLock { self.delayed.append((queue, work)) } }
        )
    }

    /// Runs the grace-period work scheduled so far, on the restorer's queue.
    func fire() {
        let work = lock.withLock { defer { delayed.removeAll() }; return delayed }
        for (q, w) in work { q.sync { w() } }
    }

    func set(_ change: (FakeMac) -> Void) { lock.withLock { change(self) } }
}

final class DisplayRestoreTests: XCTestCase {
    private func restorer(_ mac: FakeMac, enabled: Bool = true) -> DisplayStateRestorer {
        let r = DisplayStateRestorer(env: mac.env)
        r.enabled = { enabled }
        return r
    }

    /// Asleep and locked before; woken and unlocked by the session; nobody at the Mac:
    /// locked again at once, display off after the grace period, input watch released.
    func testAsleepAndLockedMacIsPutBack() {
        let mac = FakeMac()
        mac.set { $0.asleep = true; $0.locked = true }
        let r = restorer(mac)
        r.sessionStarting()
        XCTAssertEqual(mac.watching, 1)
        mac.set { $0.asleep = false; $0.locked = false; $0.clock = 160 }   // woken, unlocked remotely
        r.sessionEnded()
        XCTAssertEqual(mac.lockCalls, 1, "locked again at once")
        XCTAssertEqual(mac.offCalls, 0, "display waits for the grace period")
        mac.fire()
        XCTAssertEqual(mac.offCalls, 1)
        XCTAssertEqual(r.currentState, .idle)
        XCTAssertEqual(mac.watching, 0)
    }

    /// A Mac that was awake and unlocked is left alone.
    func testAwakeUnlockedMacIsLeftAlone() {
        let mac = FakeMac()
        let r = restorer(mac)
        r.sessionStarting()
        r.sessionEnded()
        mac.fire()
        XCTAssertEqual(mac.lockCalls + mac.offCalls, 0)
        XCTAssertEqual(mac.watching, 0)
    }

    /// Still locked at the end (nobody unlocked it): no second lock, display off.
    func testStillLockedIsNotLockedTwice() {
        let mac = FakeMac()
        mac.set { $0.asleep = true; $0.locked = true }
        let r = restorer(mac)
        r.sessionStarting()
        mac.set { $0.asleep = false }
        r.sessionEnded()
        mac.fire()
        XCTAssertEqual(mac.lockCalls, 0)
        XCTAssertEqual(mac.offCalls, 1)
    }

    /// Someone used the Mac's own keyboard or mouse during the session: theirs, untouched.
    func testLocalInputDuringSessionLeavesTheMacAsItIs() {
        let mac = FakeMac()
        mac.set { $0.asleep = true; $0.locked = true }
        let r = restorer(mac)
        r.sessionStarting()
        mac.set { $0.asleep = false; $0.locked = false; $0.lastLocal = 130 }
        r.sessionEnded()
        mac.fire()
        XCTAssertEqual(mac.lockCalls + mac.offCalls, 0)
        XCTAssertEqual(mac.watching, 0)
    }

    /// Someone touches the Mac during the grace period: the display stays on (the lock,
    /// which happens at once, already did).
    func testLocalInputDuringGraceKeepsTheDisplayOn() {
        let mac = FakeMac()
        mac.set { $0.asleep = true }
        let r = restorer(mac)
        r.sessionStarting()
        mac.set { $0.asleep = false; $0.clock = 200 }
        r.sessionEnded()
        mac.set { $0.lastLocal = 202 }
        mac.fire()
        XCTAssertEqual(mac.offCalls, 0)
        XCTAssertEqual(r.currentState, .idle)
    }

    /// A reconnect within the grace period cancels the display-off and keeps the first
    /// session's "before"; the next real end restores it.
    func testReconnectWithinGraceCarriesTheSnapshot() {
        let mac = FakeMac()
        mac.set { $0.asleep = true }
        let r = restorer(mac)
        r.sessionStarting()
        mac.set { $0.asleep = false }
        r.sessionEnded()
        r.sessionStarting()                         // back within the grace period
        mac.fire()                                  // the old timer is stale
        XCTAssertEqual(mac.offCalls, 0)
        XCTAssertEqual(r.currentState, .active(.init(displayAsleep: true, locked: false), since: 100))
        r.sessionEnded()
        mac.fire()
        XCTAssertEqual(mac.offCalls, 1)
        XCTAssertEqual(mac.watching, 0, "one watch for the two sessions, released once")
    }

    /// The owner's setting off: nothing is read, watched or done.
    func testSettingOffDoesNothing() {
        let mac = FakeMac()
        mac.set { $0.asleep = true; $0.locked = true }
        let r = restorer(mac, enabled: false)
        r.sessionStarting()
        mac.set { $0.asleep = false; $0.locked = false }
        r.sessionEnded()
        mac.fire()
        XCTAssertEqual(mac.lockCalls + mac.offCalls + mac.watching, 0)
    }

    /// Off by default, so the capture tests in this package never lock this Mac.
    func testRestorerIsOffUntilTheAppTurnsItOn() {
        XCTAssertFalse(DisplayStateRestorer(env: FakeMac().env).enabled())
    }

    // MARK: LocalInputMonitor's rule

    func testInjectedInputIsNeverLocalAndAlwaysPasses() {
        let d = LocalInputMonitor.decide(type: .keyDown, flags: [], injected: true, blocking: true)
        XCTAssertFalse(d.local)
        XCTAssertTrue(d.pass)
    }

    func testOwnInputIsLocalAndPassesWhenNotBlocking() {
        for t: CGEventType in [.mouseMoved, .keyDown, .leftMouseDown, .scrollWheel] {
            let d = LocalInputMonitor.decide(type: t, flags: [], injected: false, blocking: false)
            XCTAssertTrue(d.local)
            XCTAssertTrue(d.pass)
        }
    }

    /// Blocking holds back moves, clicks, scrolls and keys, but never the emergency
    /// shortcut's ⌃⌥⌘ chords, modifier changes or releases (nothing stays held down).
    func testBlockingRule() {
        let blocked: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
        for t in blocked {
            XCTAssertFalse(LocalInputMonitor.decide(type: t, flags: [], injected: false, blocking: true).pass, "\(t.rawValue)")
        }
        let passed: [CGEventType] = [.flagsChanged, .keyUp, .leftMouseUp, .rightMouseUp, .otherMouseUp]
        for t in passed {
            XCTAssertTrue(LocalInputMonitor.decide(type: t, flags: [], injected: false, blocking: true).pass, "\(t.rawValue)")
        }
        XCTAssertTrue(LocalInputMonitor.decide(type: .keyDown, flags: [.maskControl, .maskAlternate, .maskCommand], injected: false, blocking: true).pass)
        XCTAssertFalse(LocalInputMonitor.decide(type: .keyDown, flags: [.maskControl, .maskCommand], injected: false, blocking: true).pass)
    }

    func testMonitorIsReferenceCounted() {
        let m = LocalInputMonitor()
        m.release()                     // more releases than acquires: harmless
        XCTAssertFalse(m.localInput(since: 0))
    }

    // MARK: The device's choice (SessionOptions.after_session)

    /// Found awake and unlocked; the device chose Lock: locked at once, display left on.
    func testLockChoiceLocksAnAwakeUnlockedMac() {
        let mac = FakeMac()
        let r = restorer(mac)
        r.setChoice(.lock)
        r.sessionStarting()
        mac.set { $0.clock = 160 }
        r.sessionEnded()
        XCTAssertEqual(mac.lockCalls, 1)
        mac.fire()
        XCTAssertEqual(mac.offCalls, 0)
        XCTAssertEqual(r.currentState, .idle)
    }

    /// Lock and display off: locked at once, display off after the grace period.
    func testLockAndDisplayOffChoice() {
        let mac = FakeMac()
        let r = restorer(mac)
        r.setChoice(.lockDisplayOff)
        r.sessionStarting()
        mac.set { $0.clock = 160 }
        r.sessionEnded()
        XCTAssertEqual(mac.lockCalls, 1)
        XCTAssertEqual(mac.offCalls, 0)
        mac.fire()
        XCTAssertEqual(mac.offCalls, 1)
        XCTAssertEqual(mac.watching, 0)
    }

    /// Leave, allowed by the owner: a Mac found asleep and locked stays awake and unlocked.
    func testLeaveChoiceLeavesTheMacWhenAllowed() {
        let mac = FakeMac()
        mac.set { $0.asleep = true; $0.locked = true }
        let r = restorer(mac)
        r.setChoice(.leave)
        r.sessionStarting()
        mac.set { $0.asleep = false; $0.locked = false; $0.clock = 160 }
        r.sessionEnded()
        mac.fire()
        XCTAssertEqual(mac.lockCalls, 0)
        XCTAssertEqual(mac.offCalls, 0)
        XCTAssertEqual(mac.watching, 0)
    }

    /// Leave, but the owner turned "Let devices leave this Mac unlocked" off: put back.
    func testOwnerVetoTurnsLeaveIntoRestore() {
        let mac = FakeMac()
        mac.set { $0.asleep = true; $0.locked = true }
        let r = restorer(mac)
        r.allowsLeave = { false }
        r.setChoice(.leave)
        r.sessionStarting()
        mac.set { $0.asleep = false; $0.locked = false; $0.clock = 160 }
        r.sessionEnded()
        XCTAssertEqual(mac.lockCalls, 1)
        mac.fire()
        XCTAssertEqual(mac.offCalls, 1)
    }

    /// Someone used the Mac's own keyboard: even Lock leaves it to them.
    func testLocalUseWinsOverLock() {
        let mac = FakeMac()
        let r = restorer(mac)
        r.setChoice(.lockDisplayOff)
        r.sessionStarting()
        mac.set { $0.clock = 160; $0.lastLocal = 150 }
        r.sessionEnded()
        mac.fire()
        XCTAssertEqual(mac.lockCalls, 0)
        XCTAssertEqual(mac.offCalls, 0)
    }

    /// The plan for every choice, and an unknown value from a newer client restores.
    func testPlanTable() {
        let found = DisplayStateRestorer.Snapshot(displayAsleep: true, locked: false)
        XCTAssertTrue(DisplayStateRestorer.plan(.restore, allowsLeave: true, before: found) == (false, true))
        XCTAssertTrue(DisplayStateRestorer.plan(.lock, allowsLeave: true, before: found) == (true, false))
        XCTAssertTrue(DisplayStateRestorer.plan(.lockDisplayOff, allowsLeave: false, before: found) == (true, true))
        XCTAssertTrue(DisplayStateRestorer.plan(.leave, allowsLeave: true, before: found) == (false, false))
        XCTAssertTrue(DisplayStateRestorer.plan(.leave, allowsLeave: false, before: found) == (false, true))
        XCTAssertTrue(DisplayStateRestorer.plan(.UNRECOGNIZED(9), allowsLeave: true, before: found) == (false, true))
    }
}
