import UIKit
import XCTest

/// App Store screenshots and the App Review video, from the real iOS app in the Simulator
/// against a staged headless host (ManualHostTests with FARHAND_DEMO_FRAME, a fictional
/// desktop), so nothing from a real Mac appears.
///
/// Run with `scripts/store-shots.sh`, which starts the local Worker and the host, picks the
/// simulators and collects the attachments. Skipped unless the runner gets
/// FARHAND_STORE_SHOTS (the host's folder: invite.txt in, code.txt out).
/// FARHAND_STORE_SHOTS_SLOW=1 holds each step for the review video.
final class FarhandStoreShots: XCTestCase {
    var hostDir: URL!
    var slow = false
    let app = XCUIApplication()

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["FARHAND_STORE_SHOTS"] else {
            throw XCTSkip("set FARHAND_STORE_SHOTS (scripts/store-shots.sh)")
        }
        hostDir = URL(fileURLWithPath: dir)
        slow = env["FARHAND_STORE_SHOTS_SLOW"] == "1"
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    /// A full-resolution screenshot of the whole screen, status bar included. Redrawn
    /// upright and opaque: in landscape the raw capture is portrait pixels with an EXIF
    /// orientation, which App Store Connect doesn't go by.
    func shot(_ name: String) {
        let raw = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = raw.scale
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: raw.size, format: format).image { _ in
            raw.draw(in: CGRect(origin: .zero, size: raw.size))
        }
        let a = XCTAttachment(image: upright)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The keyboard's one-time "slide to type" card (store-shots.sh normally turns it off).
    func dismissKeyboardIntro() {
        let more = app.buttons["Continue"]
        if more.exists, more.isHittable { more.tap(); pause(1) }
    }

    func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(slow ? seconds * 2.5 : seconds))
    }

    func eventually(_ t: TimeInterval, _ what: String, _ cond: () throws -> Bool) throws {
        let end = Date().addingTimeInterval(t)
        repeat {
            if try cond() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < end
        XCTFail("timed out after \(t) s: \(what)")
        throw XCTSkip(what)
    }

    /// Pair with the staged host, then a session (landscape, portrait, keyboard), then the
    /// home screen with the Mac's preview. Also the review video's whole flow.
    func testLiveFlow() throws {
        let invite = try String(contentsOf: hostDir.appendingPathComponent("invite.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launchEnvironment["FARHAND_DEBUG_INVITE"] = invite
        app.launchArguments += ["-inputMode", "trackpad", "-steadyCaret", "-FarhandIgnoreHardwareKeyboard", "YES"]
        app.launch()
        // store-shots.sh starts the review video's recording on this, so the Simulator's
        // home screen (with the test runner's icon) stays out of it.
        try "".write(to: hostDir.appendingPathComponent("launched"), atomically: true, encoding: .utf8)

        let confirm = app.buttons["pair-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 20), "the invite asks before contacting the Mac")
        pause(1.5)
        confirm.tap()
        let sasText = app.staticTexts["sas-code"]
        XCTAssertTrue(sasText.waitForExistence(timeout: 20), "code shown on the phone")
        pause(1)
        shot("02-pair-code")
        let sas = sasText.label.filter(\.isNumber)
        XCTAssertEqual(sas.count, 6)
        pause(2)
        // The person types this on the Mac; the headless host reads it from code.txt.
        try sas.write(to: hostDir.appendingPathComponent("code.txt"), atomically: true, encoding: .utf8)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let vouch = app.buttons["sas-confirm"]
        if vouch.waitForExistence(timeout: 3) { vouch.tap() }
        let done = app.buttons["Done"]
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Studio Mac")).firstMatch
        try eventually(20, "paired: the Mac is listed") {
            if done.exists { done.tap() }
            return card.exists && !app.staticTexts["sas-code"].exists
        }
        try eventually(20, "Mac online") { card.isHittable }
        pause(1.5)

        // Session.
        card.tap()
        XCTAssertTrue(app.buttons["End session"].waitForExistence(timeout: 25), "session screen")
        pause(3)   // first frames
        dismissKeyboardIntro()
        shot("05-session-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        pause(3)
        shot("01-session-landscape")
        // A few pointer moves for the video: trackpad drags move the Mac's cursor.
        let w = app.windows.firstMatch
        for (from, to) in [((0.5, 0.6), (0.62, 0.45)), ((0.62, 0.45), (0.4, 0.5))] {
            w.coordinate(withNormalizedOffset: CGVector(dx: from.0, dy: from.1))
                .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: to.0, dy: to.1)))
            pause(0.8)
        }
        XCUIDevice.shared.orientation = .portrait
        pause(2.5)
        app.buttons["Keyboard"].tap()
        pause(2)
        dismissKeyboardIntro()
        shot("04-keyboard")
        app.buttons["Keyboard"].tap()
        pause(1)

        app.buttons["End session"].tap()
        try eventually(10, "back home") { card.exists && card.isHittable }
        pause(3)   // the card picks up the session's last frame
        shot("03-home")
        pause(1)
        // The review video stops here, before the app is torn down.
        try "".write(to: hostDir.appendingPathComponent("finished"), atomically: true, encoding: .utf8)
    }

    /// The terminal screen (Debug `-FarhandTerminalDemo`: the real Terminal screen on a
    /// scripted shell, so no Mac's files show).
    func testTerminal() throws {
        app.launchArguments += ["-FarhandTerminalDemo"]
        app.launch()
        XCTAssertTrue(app.buttons["Close terminal"].waitForExistence(timeout: 15), "terminal screen")
        pause(7)   // the scripted commands finish typing
        shot("06-terminal")
    }

    /// The locked-Mac Unlock prompt (Debug `-FarhandDemoUnlock`).
    func testUnlock() throws {
        app.launchArguments += ["-FarhandDemoUnlock"]
        app.launch()
        pause(4)
        shot("07-unlock")
    }
}
