import FarhandCore
import XCTest
@testable import FarhandClient

final class KeyMappingTests: XCTestCase {
    func testMacKeyCodes() {
        XCTAssertEqual(KeyMapping.usage(macKeyCode: 0x00), 0x04)  // A
        XCTAssertEqual(KeyMapping.usage(macKeyCode: 0x24), 0x28)  // Return
        XCTAssertEqual(KeyMapping.usage(macKeyCode: 0x37), 0xE3)  // Left Command
        XCTAssertEqual(KeyMapping.usage(macKeyCode: 0x69), 0x68)  // F13 wins over PrintScreen
        XCTAssertNil(KeyMapping.usage(macKeyCode: 0xFF))
    }

    func testTablesAreInverse() {
        for (vk, usage) in HIDTable.macVKToUsage {
            XCTAssertEqual(HIDTable.usageToMacVK[usage], vk, "usage \(usage)")
        }
    }

    func testMacModifierFlags() {
        // Left cmd + right shift (device bits) + device-independent bits.
        let f: UInt = (1 << 20) | 0x08 | (1 << 17) | 0x04
        XCTAssertEqual(KeyMapping.modifiers(macFlags: f), 0x08 | 0x20)
        // Synthetic: only device-independent control.
        XCTAssertEqual(KeyMapping.modifiers(macFlags: 1 << 18), 0x01)
    }

    func testFlagsChangedTransition() {
        let down = KeyMapping.modifierTransition(macKeyCode: 0x3A, macFlags: (1 << 19) | 0x20)
        XCTAssertEqual(down?.usage, 0xE2); XCTAssertEqual(down?.down, true)
        let up = KeyMapping.modifierTransition(macKeyCode: 0x3A, macFlags: 0)
        XCTAssertEqual(up?.down, false)
        XCTAssertNil(KeyMapping.modifierTransition(macKeyCode: 0x00, macFlags: 0))
    }

    func testIOSModifiers() {
        XCTAssertEqual(KeyMapping.modifiers(iosFlags: (1 << 20) | (1 << 17)), 0x0A)
    }

    func testTapWithModifiers() {
        let msgs = KeyMapping.tap(usage: 0x06, modifiers: 0x08) // ⌘C
        let keys = msgs.map { ($0.key.usage, $0.key.down, $0.key.modifiers) }
        XCTAssertEqual(keys.map(\.0), [0xE3, 0x06, 0x06, 0xE3])
        XCTAssertEqual(keys.map(\.1), [true, true, false, false])
        XCTAssertEqual(keys[1].2, 0x08)
        XCTAssertEqual(keys[3].2, 0)
    }

    func testStickyModifiers() {
        var s = StickyModifiers()
        s.tap(0xE3)
        XCTAssertEqual(s.state(0xE3), .latched)
        let wrapped = s.wrap(KeyMapping.tap(usage: 0x19))
        XCTAssertEqual(wrapped.map(\.key.usage), [0xE3, 0x19, 0x19, 0xE3])
        XCTAssertTrue(s.isEmpty, "latched releases after one use")

        s.tap(0xE1); s.tap(0xE1)
        XCTAssertEqual(s.state(0xE1), .locked)
        _ = s.wrap(KeyMapping.tap(usage: 0x04))
        XCTAssertEqual(s.state(0xE1), .locked, "locked survives")
        s.tap(0xE1)
        XCTAssertTrue(s.isEmpty)
    }

    func testCharacterUsages() {
        XCTAssertEqual(KeyMapping.usage(forCharacter: "c"), 0x06)
        XCTAssertEqual(KeyMapping.usage(forCharacter: "0"), 0x27)
        XCTAssertEqual(KeyMapping.usage(forCharacter: "1"), 0x1E)
        XCTAssertEqual(KeyMapping.usage(forCharacter: "/"), 0x38)
        XCTAssertNil(KeyMapping.usage(forCharacter: "é"))
    }
}

