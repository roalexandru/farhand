import CoreGraphics
import FarhandCore
import XCTest
@testable import FarhandHost

final class RecordingSink: EventSink {
    var events: [CGEvent] = []
    func post(_ event: CGEvent) { events.append(event) }
}

final class InputInjectorTests: XCTestCase {
    var sink: RecordingSink!
    var inj: InputInjector!
    let opts = FHSessionOptions()

    override func setUp() {
        sink = RecordingSink()
        inj = InputInjector(sink: sink, displayBounds: CGRect(x: 0, y: 0, width: 1512, height: 982))
    }

    func testMoveMapsNormalizedToDisplay() {
        inj.handle(Channel.move(seq: 1, x: 0.5, y: 0.25), options: opts)
        let e = sink.events.last!
        XCTAssertEqual(e.type, .mouseMoved)
        XCTAssertEqual(e.location.x, 756, accuracy: 0.01)
        XCTAssertEqual(e.location.y, 245.5, accuracy: 0.01)
        inj.handle(Channel.move(seq: 2, x: 1, y: 1), options: opts)
        XCTAssertEqual(sink.events.last!.location.x, 1511, accuracy: 0.01, "stays on this display")
    }

    func testOffsetDisplay() {
        inj.displayBounds = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        inj.handle(Channel.move(seq: 1, x: 0, y: 0), options: opts)
        XCTAssertEqual(sink.events.last!.location, CGPoint(x: -1920, y: -200))
    }

    func testDoubleClickCarriesClickState() {
        inj.handle(Channel.button(.left, down: true, x: 0.1, y: 0.1, clickCount: 2), options: opts)
        inj.handle(Channel.button(.left, down: false, x: 0.1, y: 0.1, clickCount: 2), options: opts)
        let downs = sink.events.filter { $0.type == .leftMouseDown }
        let ups = sink.events.filter { $0.type == .leftMouseUp }
        XCTAssertEqual(downs.count, 1); XCTAssertEqual(ups.count, 1)
        XCTAssertEqual(downs[0].getIntegerValueField(.mouseEventClickState), 2)
    }

    func testDragWhileButtonHeld() {
        inj.handle(Channel.button(.left, down: true, x: 0.1, y: 0.1), options: opts)
        inj.handle(Channel.move(seq: 1, x: 0.3, y: 0.3), options: opts)
        XCTAssertEqual(sink.events.last!.type, .leftMouseDragged)
        inj.handle(Channel.button(.left, down: false, x: 0.3, y: 0.3), options: opts)
        inj.handle(Channel.move(seq: 2, x: 0.4, y: 0.4), options: opts)
        XCTAssertEqual(sink.events.last!.type, .mouseMoved)
    }

    func testStrayButtonUpIgnored() {
        inj.handle(Channel.button(.right, down: false, x: 0.5, y: 0.5), options: opts)
        XCTAssertFalse(sink.events.contains { $0.type == .rightMouseUp })
    }

    func testKeyMappingAndModifierFlags() {
        inj.handle(Channel.key(usage: 0xE3, down: true, modifiers: 0x08), options: opts) // ⌘ down
        inj.handle(Channel.key(usage: 0x06, down: true, modifiers: 0x08), options: opts) // C
        let flagsChanged = sink.events[0]
        XCTAssertEqual(flagsChanged.type, .flagsChanged)
        XCTAssertEqual(flagsChanged.getIntegerValueField(.keyboardEventKeycode), 0x37)
        let c = sink.events[1]
        XCTAssertEqual(c.type, .keyDown)
        XCTAssertEqual(c.getIntegerValueField(.keyboardEventKeycode), 0x08)
        XCTAssertTrue(c.flags.contains(.maskCommand))
    }

    func testCtrlCmdSwap() {
        var o = FHSessionOptions()
        o.swapCtrlCmd = true
        inj.handle(Channel.key(usage: 0xE0, down: true, modifiers: 0x01), options: o) // Ctrl from Windows-style client
        XCTAssertEqual(sink.events[0].getIntegerValueField(.keyboardEventKeycode), 0x37, "becomes ⌘")
        inj.handle(Channel.key(usage: 0x19, down: true, modifiers: 0x01), options: o) // V
        XCTAssertTrue(sink.events[1].flags.contains(.maskCommand))
        XCTAssertFalse(sink.events[1].flags.contains(.maskControl))
    }

    func testReleaseAllLiftsEverything() {
        inj.handle(Channel.key(usage: 0xE1, down: true, modifiers: 0x02), options: opts)
        inj.handle(Channel.key(usage: 0x04, down: true, modifiers: 0x02), options: opts)
        inj.handle(Channel.button(.left, down: true, x: 0.2, y: 0.2), options: opts)
        sink.events.removeAll()
        inj.releaseAll()
        XCTAssertTrue(inj.heldKeysForTests.isEmpty)
        XCTAssertTrue(inj.heldButtonsForTests.isEmpty)
        let types = sink.events.map(\.type)
        XCTAssertEqual(types, [.keyUp, .flagsChanged, .leftMouseUp], "non-modifiers first, then modifiers, then buttons")
        XCTAssertFalse(sink.events.last!.flags.contains(.maskShift))
    }

    func testScrollDirectionAndPhase() {
        inj.handle(Channel.scroll(dx: 0, dy: 30, phase: .changed), options: opts)
        let e = sink.events.last!
        XCTAssertEqual(e.type, .scrollWheel)
        XCTAssertEqual(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -30, "+dy => see lower content")
        XCTAssertEqual(e.getIntegerValueField(.scrollWheelEventIsContinuous), 1)
        XCTAssertEqual(e.getIntegerValueField(CGEventField(rawValue: 99)!), 2)
        inj.handle(Channel.scroll(dx: 0, dy: 5, phase: .momentum), options: opts)
        XCTAssertEqual(sink.events.last!.getIntegerValueField(.scrollWheelEventMomentumPhase), 2)
    }

    func testUnicodeTextChunks() {
        let s = String(repeating: "é", count: 25)
        inj.handle(Channel.text(s), options: opts)
        XCTAssertEqual(sink.events.count, 4, "two chunks × down/up")
        var len = 0
        var buf = [UniChar](repeating: 0, count: 32)
        sink.events[0].keyboardGetUnicodeString(maxStringLength: 32, actualStringLength: &len, unicodeString: &buf)
        XCTAssertEqual(len, 20)
        XCTAssertEqual(String(utf16CodeUnits: buf, count: len), String(repeating: "é", count: 20))
    }

    func testArrowKeysCarryFnFlag() {
        inj.handle(Channel.key(usage: 0x50, down: true, modifiers: 0), options: opts)
        XCTAssertTrue(sink.events[0].flags.contains(.maskSecondaryFn))
        XCTAssertEqual(sink.events[0].getIntegerValueField(.keyboardEventKeycode), 0x7B)
    }

    // MARK: hostile values (security review F-15 / F-29): no trap, nothing injected

    func testNonFiniteScrollIsIgnored() {
        for (dx, dy) in [(Float.nan, 1), (0, Float.infinity), (-Float.infinity, Float.nan)] as [(Float, Float)] {
            inj.handle(Channel.scroll(dx: dx, dy: dy, phase: .changed), options: opts)
        }
        XCTAssertTrue(sink.events.isEmpty)
    }

    func testHugeScrollIsClamped() {
        inj.handle(Channel.scroll(dx: -1e30, dy: 3e38, phase: .changed), options: opts)
        let e = sink.events.last!
        XCTAssertEqual(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -Int64(ChannelLimits.maxScrollDelta))
        XCTAssertEqual(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), Int64(ChannelLimits.maxScrollDelta))
        XCTAssertEqual(InputInjector.wheelDelta(.nan), 0)
        XCTAssertEqual(InputInjector.wheelDelta(-.greatestFiniteMagnitude), -Int32(ChannelLimits.maxScrollDelta))
    }

    func testUnrecognizedButtonIsIgnored() {
        var m = Channel.button(.left, down: true, x: 0.5, y: 0.5)
        m.pointerButton.button = .UNRECOGNIZED(-1)   // used to trap in UInt32(_:)
        inj.handle(m, options: opts)
        m.pointerButton.button = .UNRECOGNIZED(Int.max)
        inj.handle(m, options: opts)
        XCTAssertTrue(sink.events.isEmpty, "no move, no click")
        XCTAssertTrue(inj.heldButtonsForTests.isEmpty)
    }

    func testExtraButtonsMapToCGButtonNumbers() {
        inj.handle(Channel.button(.middle, down: true, x: 0.5, y: 0.5), options: opts)
        inj.handle(Channel.button(.back, down: true, x: 0.5, y: 0.5), options: opts)
        inj.handle(Channel.button(.forward, down: true, x: 0.5, y: 0.5), options: opts)
        let downs = sink.events.filter { $0.type == .otherMouseDown }.map { $0.getIntegerValueField(.mouseEventButtonNumber) }
        XCTAssertEqual(downs, [2, 3, 4])
        inj.releaseAll()
        XCTAssertTrue(inj.heldButtonsForTests.isEmpty)
    }

    func testClickCountIsClamped() {
        inj.handle(Channel.button(.left, down: true, x: 0.1, y: 0.1, clickCount: .max), options: opts)
        XCTAssertEqual(sink.events.last!.getIntegerValueField(.mouseEventClickState), 3)
    }

    func testOversizedTextIsBounded() {
        inj.handle(Channel.text(String(repeating: "a", count: ChannelLimits.maxTextUTF16 * 4)), options: opts)
        XCTAssertEqual(sink.events.count, (ChannelLimits.maxTextUTF16 + 19) / 20 * 2, "at most maxTextUTF16 units are typed")
    }

    func testBlockedReason() {
        let media = ScreenCaptureMedia(injector: inj) { PermissionsSnapshot(screenRecording: true, accessibility: false, launchAtLogin: false) }
        XCTAssertEqual(media.hostingBlockedReason(), .permissionsMissing)
        let ok = ScreenCaptureMedia(injector: inj) { PermissionsSnapshot(screenRecording: true, accessibility: true, launchAtLogin: false) }
        XCTAssertNil(ok.hostingBlockedReason())
        ok.isPaused = { true }
        XCTAssertEqual(ok.hostingBlockedReason(), .hostPaused)
    }

    /// ⌘⌥Esc opens Force Quit instead of posting an Esc macOS would ignore; the
    /// modifiers still go through and are released, and other Esc chords are untouched.
    func testCommandOptionEscapeOpensForceQuit() {
        var opened = 0
        inj.openForceQuit = { opened += 1 }
        func key(_ u: UInt32, _ down: Bool) { inj.handle(Channel.key(usage: u, down: down, modifiers: 0), options: opts) }
        key(0xE3, true); key(0xE2, true); key(0x29, true); key(0x29, false); key(0xE2, false); key(0xE3, false)
        XCTAssertEqual(opened, 1)
        let keyEvents = sink.events.filter { $0.type == .keyDown || $0.type == .keyUp }
        XCTAssertTrue(keyEvents.isEmpty, "no Esc posted")
        XCTAssertEqual(sink.events.filter { $0.type == .flagsChanged }.count, 4)
        XCTAssertEqual(sink.events.last?.flags.intersection([.maskCommand, .maskAlternate]), [])

        // Right-hand modifiers count too.
        key(0xE7, true); key(0xE6, true); key(0x29, true); key(0x29, false); key(0xE6, false); key(0xE7, false)
        XCTAssertEqual(opened, 2)

        // ⌘⌥⇧Esc, ⌘Esc and plain Esc are ordinary keys.
        sink.events.removeAll()
        key(0xE3, true); key(0xE2, true); key(0xE1, true); key(0x29, true); key(0x29, false); key(0xE1, false); key(0xE2, false); key(0xE3, false)
        key(0xE3, true); key(0x29, true); key(0x29, false); key(0xE3, false)
        key(0x29, true); key(0x29, false)
        XCTAssertEqual(opened, 2)
        XCTAssertEqual(sink.events.filter { $0.type == .keyDown }.count, 3)
    }

    func testForceQuitMenuItemMatchesOnShortcut() {
        XCTAssertTrue(ForceQuitPanel.isForceQuitShortcut(virtualKey: 0x35, character: nil))
        XCTAssertTrue(ForceQuitPanel.isForceQuitShortcut(virtualKey: nil, character: "\u{1B}"))
        XCTAssertFalse(ForceQuitPanel.isForceQuitShortcut(virtualKey: 0x0C, character: "Q"))
    }
}
