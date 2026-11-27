import Carbon.HIToolbox
import XCTest
@testable import FarhandHost

/// Security review F-11: the emergency shortcut reports whether it actually works.
final class GlobalHotkeyTests: XCTestCase {
    func testRegistrationStateIsConsistent() {
        // An unusual combination nobody else is likely to hold.
        let hk = GlobalHotkey(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey | optionKey | shiftKey)) {}
        XCTAssertEqual(hk.isRegistered, hk.failureDescription == nil)
        XCTAssertEqual(hk.isRegistered, hk.status == noErr)
    }

    func testFailureIsDescribed() {
        XCTAssertTrue(GlobalHotkey.describe(OSStatus(eventHotKeyExistsErr)).contains("another app"))
        XCTAssertTrue(GlobalHotkey.describe(-1).contains("-1"))
    }
}
