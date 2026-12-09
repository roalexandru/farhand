import E2EProtocol
@testable import FarhandCore
import Foundation
import ImageIO
import XCTest

/// Sessions that start while nobody is at the Mac: the display asleep, then also locked.
/// The client sends no input, as when someone connects and waits: the picture must show
/// the Mac, not black, also past the ~10 s after which the lock screen turns a woken
/// display off again (seen on a real Mac, 2026-11-29: black until the mouse moved).
///
/// Run with `scripts/e2e-vm.sh run --suite sleep`. It locks the VM's session and leaves it
/// locked: the run stops the VM afterwards, and it signs in again on the next start.
final class FarhandVMDisplaySleepTests: VMTestCase {
    override class var clientName: String { "E2E sleep client" }

    func test01_pairing() throws {
        try pairThroughMacUI(wrongCodeFirst: false)
    }

    func test02_displayAsleep() throws {
        try sessionShowsScreen(after: "pmset displaysleepnow", label: "asleep")
    }

    func test03_displayAsleepAndLocked() throws {
        try agent.post(AgentAPI.Path.lockScreen, Empty())
        pump(3)
        try sessionShowsScreen(after: "pmset displaysleepnow", label: "locked")
    }

    /// Still locked from test03. Asleep again, a session must light the display within a
    /// few seconds with no input from the client (the host's pointer nudge), and the client
    /// must learn that the Mac is locked (its Unlock button). Judged on the VM's own screen
    /// (VNC): its capture keeps running while the display is off, so frames can't tell.
    func test04_lockedDisplayWakesAndReportsLock() throws {
        _ = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "pmset displaysleepnow"), as: ShellResult.self)
        pump(15)
        XCTAssertLessThan(try vmScreenBrightness(), 5, "the VM's display is asleep before connecting")
        let (s, rec) = try connect()
        defer { s.end(); pump(2) }
        pump(5)
        let brightness = try vmScreenBrightness()
        print("METRIC e2e locked_wake_vnc_brightness=\(Int(brightness))")
        XCTAssertGreaterThan(brightness, 20, "the display is still dark 5 s into a session with no input")
        try waitFor(3, "lock status") { rec.hostStatus?.screenLocked == true }

        // The Unlock button's messages with a wrong, made-up password: they reach the
        // lock screen and the Mac stays locked (never the VM's real password).
        for m in Channel.unlock(password: "farhand-e2e-wrong") { s.send(m) }
        pump(3)
        XCTAssertEqual(rec.hostStatus?.screenLocked, true, "a wrong password leaves the Mac locked")
        XCTAssertEqual(rec.phase, .live)
    }

    /// Still locked from test03. A session that found the display asleep turns it off again
    /// when it ends ("Put this Mac back as it was"), after the grace period, not at once.
    func test05_displayOffAgainAfterSession() throws {
        _ = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "pmset displaysleepnow"), as: ShellResult.self)
        pump(15)
        XCTAssertLessThan(try vmScreenBrightness(), 5, "the VM's display is asleep before connecting")
        let (s, _) = try connect()
        pump(5)
        XCTAssertGreaterThan(try vmScreenBrightness(), 20, "the session woke the display")
        let t0 = Date()
        s.end()
        pump(2)
        XCTAssertGreaterThan(try vmScreenBrightness(), 20, "still on during the grace period (a reconnect wouldn't flicker)")
        try waitFor(20, "the display is off again") { try self.vmScreenBrightness() < 5 }
        print("METRIC e2e display_off_after_end_ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
    }

    /// Someone at the Mac (input over VNC, the VM's own keyboard) during the session: the
    /// display is theirs and stays on after the session ends.
    func test06_localInputKeepsTheDisplayOn() throws {
        _ = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "pmset displaysleepnow"), as: ShellResult.self)
        pump(15)
        let (s, _) = try connect()
        pump(3)
        try vmVNC(["key", "shift"])
        pump(1)
        s.end()
        pump(15)
        let b = try vmScreenBrightness()
        print("METRIC e2e local_input_display_after_end_brightness=\(Int(b))")
        XCTAssertGreaterThan(b, 20, "the display was turned off on someone using the Mac")
    }

    /// The device chose "Leave It as It Is" (the owner allows it by default): a session that
    /// found the display asleep leaves it on when it ends, unlike test05. The host says it
    /// honours the choice in HostFeatures.
    func test07_leaveChoiceKeepsTheDisplayOn() throws {
        _ = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "pmset displaysleepnow"), as: ShellResult.self)
        pump(15)
        XCTAssertLessThan(try vmScreenBrightness(), 5, "the VM's display is asleep before connecting")
        let (s, rec) = try connect(afterSession: .leave)
        try waitFor(5, "host features") { rec.features != nil }
        XCTAssertEqual(rec.features?.afterSession, true, "the host honours SessionOptions.after_session")
        XCTAssertEqual(rec.features?.afterSessionLeave, true, "the owner lets devices leave it (default)")
        pump(3)
        s.end()
        pump(15)
        let b = try vmScreenBrightness()
        print("METRIC e2e leave_choice_display_after_end_brightness=\(Int(b))")
        XCTAssertGreaterThan(b, 20, "the display was turned off although the device chose to leave it")
    }

    /// Runs `command` (puts the display to sleep), waits, connects, waits 20 s with no
    /// input and checks the newest frame isn't black.
    private func sessionShowsScreen(after command: String, label: String) throws {
        _ = try agent.call(AgentAPI.Path.shell, ShellCommand(command: command), as: ShellResult.self)
        pump(15)
        let (s, rec) = try connect()
        defer { s.end(); pump(2) }
        pump(20)
        let luma = rec.counter.luma
        // With no input from anyone, the host's pointer nudges keep the Mac's input idle
        // time short (they're what keeps a locked display on).
        let idle = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print $NF; exit}'"), as: ShellResult.self)
        let idleSeconds = (Double(idle.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .infinity) / 1e9
        print("METRIC e2e \(label)_display_luma=\(Int(luma)) frames=\(rec.counter.frames) input_idle_s=\(String(format: "%.1f", idleSeconds))")
        XCTAssertLessThan(idleSeconds, 8, "the host keeps the Mac's input idle time short during a session")
        XCTAssertGreaterThan(luma, 20, "the picture is black 20 s into a session started with the display \(label)")
    }
}
