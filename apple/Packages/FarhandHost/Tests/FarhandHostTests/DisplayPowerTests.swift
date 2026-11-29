import XCTest
import IOKit.pwr_mgt
@testable import FarhandHost

final class DisplayPowerTests: XCTestCase {
    /// A display that is listed only after a few polls (waking up) is still found.
    func testWaitForRetriesUntilDisplayAppears() async throws {
        var calls = 0
        let v = try await DisplayPower.waitFor(attempts: 5, interval: .milliseconds(1)) { () -> Int? in
            calls += 1; return calls >= 3 ? 42 : nil
        }
        XCTAssertEqual(v, 42)
        XCTAssertEqual(calls, 3)
    }

    /// A display that never comes back gives up after the attempts (then .noDisplay).
    func testWaitForGivesUp() async throws {
        var calls = 0
        let v = try await DisplayPower.waitFor(attempts: 4, interval: .milliseconds(1)) { () -> Int? in calls += 1; return nil }
        XCTAssertNil(v)
        XCTAssertEqual(calls, 4)
    }

    /// The error a phone shows says what to do, not "CaptureError error 0".
    func testNoDisplayMessageIsReadable() {
        XCTAssertTrue(CaptureError.noDisplay.localizedDescription.contains("asleep"))
    }

    /// The keep-awake assertion can be taken and released.
    func testKeepAwakeAssertion() throws {
        let id = try XCTUnwrap(DisplayPower.keepAwake())
        XCTAssertEqual(IOPMAssertionRelease(id), kIOReturnSuccess)
    }

    /// A live session nudges the pointer only once nobody has used the Mac for a while,
    /// and well within the ~10 s the lock screen leaves a woken display on.
    func testNudgeOnlyWhenIdle() {
        XCTAssertFalse(DisplayPower.shouldNudge(idleSeconds: 0))
        XCTAssertFalse(DisplayPower.shouldNudge(idleSeconds: 2.9))
        XCTAssertTrue(DisplayPower.shouldNudge(idleSeconds: 3))
        XCTAssertTrue(DisplayPower.shouldNudge(idleSeconds: 600))
        XCTAssertLessThan(DisplayPower.nudgeAfterIdle + DisplayPower.activityInterval, 10)
    }

    /// Reading the idle time works without any permission (it's what gates the nudge).
    func testInputIdleSecondsIsReadable() {
        XCTAssertGreaterThanOrEqual(DisplayPower.inputIdleSeconds(), 0)
    }
}
