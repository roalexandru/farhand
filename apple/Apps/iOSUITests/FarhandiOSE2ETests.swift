import UIKit
import XCTest

/// End-to-end with the real iOS app in the Simulator and the real Farhand Mac app in the
/// test VM: pair through the UI (the Mac side is played by FarhandE2EAgent), start a
/// session, tap and type on the Mac, run a terminal command, end, and revoke.
///
/// Run with `scripts/e2e-vm.sh run --suite ios`. Skipped unless the runner gets
/// FARHAND_E2E_AGENT (set as TEST_RUNNER_FARHAND_E2E_AGENT by the script).
final class FarhandiOSE2ETests: XCTestCase {
    var agent: URL!
    let app = XCUIApplication()

    override func setUpWithError() throws {
        guard let s = ProcessInfo.processInfo.environment["FARHAND_E2E_AGENT"], let u = URL(string: s) else {
            throw XCTSkip("set FARHAND_E2E_AGENT (scripts/e2e-vm.sh run --suite ios)")
        }
        agent = u
        continueAfterFailure = false
    }

    // MARK: Agent

    @discardableResult
    func call(_ path: String, _ body: [String: Any] = [:], timeout: TimeInterval = 40) throws -> Any {
        var req = URLRequest(url: agent.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = timeout
        let done = expectation(description: path)
        let box = Box()
        URLSession.shared.dataTask(with: req) { d, r, e in
            box.set((d, (r as? HTTPURLResponse)?.statusCode ?? 0, e))
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: timeout + 1)
        let result = box.get()
        if let e = result.2 { throw e }
        let json = try JSONSerialization.jsonObject(with: result.0 ?? Data())
        guard result.1 == 200 else { throw NSError(domain: "agent", code: result.1, userInfo: [NSLocalizedDescriptionKey: "\(path): \(json)"]) }
        return json
    }

    func dict(_ path: String, _ body: [String: Any] = [:]) throws -> [String: Any] {
        try XCTUnwrap(try call(path, body) as? [String: Any])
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

    func bannerVisible() throws -> Bool { try dict("/farhand")["bannerVisible"] as? Bool == true }

    // MARK: Test

    func testPairControlTerminalRevoke() throws {
        _ = try call("/prompts/allow")
        _ = try call("/farhand/revoke", ["names": []]) // a clean slate in the test VM
        let health = try dict("/health")
        let screen = try XCTUnwrap(health["screen"] as? [String: Double])
        let link = try XCTUnwrap(try dict("/farhand/pair/link")["url"] as? String)

        // Pair: the app opens the invite (Debug builds read it from the environment).
        app.launchEnvironment["FARHAND_DEBUG_INVITE"] = link
        app.launchArguments += ["-inputMode", "touch", "-steadyCaret"]
        app.launch()
        let confirm = app.buttons["pair-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the invite asks before contacting the Mac")
        let macName = app.staticTexts["pair-confirm-name"].label
            .replacingOccurrences(of: "Pair with ", with: "").replacingOccurrences(of: "?", with: "")
        confirm.tap()
        let sasText = app.staticTexts["sas-code"]
        XCTAssertTrue(sasText.waitForExistence(timeout: 15), "code shown on the phone")
        let sas = sasText.label.filter(\.isNumber)
        XCTAssertEqual(sas.count, 6)
        try call("/farhand/pair/approve", ["code": sas])
        let vouch = app.buttons["sas-confirm"]
        if vouch.waitForExistence(timeout: 2) { vouch.tap() }
        // A sheet opened from a link closes by itself once paired; a scanned one shows Done.
        let done = app.buttons["Done"]
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", macName)).firstMatch
        try eventually(15, "paired: the Mac is listed") {
            if done.exists { done.tap() }
            return card.exists && !app.staticTexts["sas-code"].exists
        }
        try call("/farhand/pair/close")

        // Session.
        try eventually(20, "Mac online on the card") { card.label.contains("Online") || card.label.contains("Ready") || card.isHittable }
        card.tap()
        XCTAssertTrue(app.buttons["End session"].waitForExistence(timeout: 20), "session screen")
        try eventually(15, "banner on the Mac") { try bannerVisible() }

        // Tap: the remote screen is letterboxed (fit) and centred in the window.
        let target = try dict("/target/show")
        let pad = try XCTUnwrap(target["pad"] as? [String: Double])
        let goal = CGPoint(x: pad["x"]! + pad["w"]! / 2, y: pad["y"]! + pad["h"]! / 2)
        let view = app.windows.firstMatch.frame
        let scale = min(view.width / screen["w"]!, view.height / screen["h"]!)
        let content = CGRect(x: (view.width - screen["w"]! * scale) / 2, y: (view.height - screen["h"]! * scale) / 2,
                             width: screen["w"]! * scale, height: screen["h"]! * scale)
        RunLoop.current.run(until: Date().addingTimeInterval(1)) // first frames, viewport set up
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: content.minX + goal.x * scale, dy: content.minY + goal.y * scale)).tap()
        var click: [String: Any]?
        try eventually(8, "tap clicked on the Mac") {
            click = (try dict("/target/state")["clicks"] as? [[String: Any]])?.first
            return click != nil
        }
        let cx = click?["x"] as? Double ?? 0, cy = click?["y"] as? Double ?? 0
        print("E2E iOS tap aimed at (\(Int(goal.x)), \(Int(goal.y))), landed at (\(Int(cx)), \(Int(cy)))")
        XCTAssertEqual(cx, goal.x, accuracy: 30, "a phone point is ~5 Mac points")
        XCTAssertEqual(cy, goal.y, accuracy: 30)

        // Keyboard: the software keyboard types into the focused text view on the Mac.
        app.buttons["Keyboard"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.typeText("hello e2e")
        try eventually(8, "typed text on the Mac") {
            (try dict("/target/state")["text"] as? String ?? "").contains("hello e2e")
        }
        // Paste key: what's copied on the phone is typed on the Mac, no "Allow Paste?" prompt.
        UIPasteboard.general.string = " pasted ✓"
        let paste = app.buttons["paste-key"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "paste key on the key strip")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "key-strip"
        shot.lifetime = .keepAlways
        add(shot)
        paste.tap()
        try eventually(8, "pasted text on the Mac") {
            (try dict("/target/state")["text"] as? String ?? "").contains("hello e2e pasted ✓")
        }
        // Shared clipboard: copied on the Mac, ready on the phone (the app says so).
        let shared = "copied on the Mac for the phone"
        _ = try call("/pasteboard/set", ["text": shared])
        // The Mac notices within 0.5 s and the phone says so for 4 s. One look at the screen
        // takes about 4 s while video plays (the app never goes idle), so there are only two
        // looks: wait until the message must be up, so the first one already sees it.
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(app.staticTexts["Copied on the Mac: paste it here too"].waitForExistence(timeout: 5), "shared clipboard reached the phone")
        // Touch and hold: the copied text goes on the Mac's clipboard instead. The phone's
        // clipboard now holds what Farhand itself put there, so iOS has no "Allow Paste"
        // question (it asks only for another app's text, and that prompt isn't reliably
        // reachable from a UI test: it stayed up unseen for a whole run, 2026-12-05).
        // First something else on the Mac's clipboard that is never shared: a copied file.
        _ = try call("/shell", ["command": "osascript -e 'set the clipboard to (POSIX file \"/etc/hosts\")'"])
        try eventually(5, "a copied file on the Mac's clipboard") { try dict("/pasteboard")["text"] as? String != shared }
        paste.press(forDuration: 1.0)
        let toClipboard = app.buttons["Copy to the Mac's Clipboard"]
        XCTAssertTrue(toClipboard.waitForExistence(timeout: 5), "touch-and-hold menu")
        toClipboard.tap()
        // A tap on the menu item while the menu is still opening does nothing and leaves
        // the menu up: tap again, but only while it can really be tapped.
        try eventually(20, "text on the Mac's clipboard") {
            if try dict("/pasteboard")["text"] as? String == shared { return true }
            if toClipboard.exists, toClipboard.isHittable { toClipboard.tap() }
            return false
        }
        app.buttons["Keyboard"].tap()

        // End.
        app.buttons["End session"].tap()
        try eventually(5, "banner gone after End") { try !bannerVisible() }

        // Terminal (iPhone → Mac shell): the command leaves a file the agent reads.
        let marker = "/Users/Shared/farhand-e2e/ios-term.txt"
        _ = try call("/shell", ["command": "rm -f \(marker)"])
        let openTerminal = app.buttons["Open Terminal"].firstMatch
        XCTAssertTrue(openTerminal.waitForExistence(timeout: 10))
        openTerminal.tap()
        XCTAssertTrue(app.buttons["Close terminal"].waitForExistence(timeout: 20), "terminal screen")
        RunLoop.current.run(until: Date().addingTimeInterval(3)) // shell prompt
        app.typeText("echo ios-$((6*7)) > \(marker)\n")
        try eventually(10, "terminal command ran on the Mac") {
            (try dict("/shell", ["command": "cat \(marker) 2>/dev/null"])["output"] as? String ?? "").contains("ios-42")
        }
        // Select Text: several lines of output are all there to select and copy.
        app.typeText("printf 'first-%s\\nsecond-%s\\n' a b\n")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.buttons["terminal-select-text"].tap()
        let textView = app.textViews["terminal-text"]
        XCTAssertTrue(textView.waitForExistence(timeout: 5), "Select Text sheet")
        let selectable = textView.value as? String ?? ""
        XCTAssertTrue(selectable.contains("first-a") && selectable.contains("second-b"), "both lines selectable: \(selectable.suffix(200))")
        app.buttons["terminal-copy-all"].tap()
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 2))
        app.buttons["Done"].firstMatch.tap()
        app.buttons["Close terminal"].tap()

        // Revoke on the Mac: the phone can no longer reach it.
        let revoked = try XCTUnwrap(try dict("/farhand/revoke", ["names": []])["names"] as? [String])
        XCTAssertEqual(revoked.count, 1, "exactly this phone was paired: \(revoked)")
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (Data?, Int, Error?) = (nil, 0, nil)
    func set(_ v: (Data?, Int, Error?)) { lock.lock(); value = v; lock.unlock() }
    func get() -> (Data?, Int, Error?) { lock.lock(); defer { lock.unlock() }; return value }
}
