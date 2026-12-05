import AppKit
@testable import FarhandHost
import XCTest

/// The privacy screen's windows. Never shown here: a test must not cover this Mac's screen.
@MainActor
final class PrivacyCoverTests: XCTestCase {
    func testPanelNeverTakesClicksAndIsKeptOutOfTheStream() {
        let p = PrivacyCover.makePanel()
        XCTAssertTrue(p.ignoresMouseEvents, "injected clicks must reach the apps underneath")
        XCTAssertEqual(p.title, PrivacyScreenWindow.title)
        XCTAssertTrue(ScreenCaptureMedia.privateWindowTitles.contains(PrivacyScreenWindow.title))
        XCTAssertFalse(p.canBecomeKey)
        XCTAssertTrue(p.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(p.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    /// Above the menu bar and Dock normally; under the menu bar when the emergency
    /// shortcut is unavailable, so Farhand's menu can still end the session.
    func testLevels() {
        XCTAssertGreaterThan(PrivacyCover.coverLevel.rawValue, NSWindow.Level.mainMenu.rawValue)
        XCTAssertGreaterThan(PrivacyCover.coverLevel.rawValue, NSWindow.Level.statusBar.rawValue)
        XCTAssertLessThan(PrivacyCover.underMenuBarLevel.rawValue, NSWindow.Level.mainMenu.rawValue)
    }

    func testHiddenCoverHasNoWindows() {
        let c = PrivacyCover()
        c.hide()
        XCTAssertNil(c.style)
        XCTAssertTrue(c.panels.isEmpty)
    }
}
