@testable import FarhandCore
import XCTest

/// `Channel.paste`: copied text typed into the host's focused app.
final class PasteTests: XCTestCase {
    /// Text and Return presses in order, as a compact string: "[RET]" for each Return tap.
    private func render(_ messages: [FHChannelMessage]) -> String {
        var out = ""
        for m in messages {
            switch m.kind {
            case .text(let t)?: out += t.text
            case .key(let k)?:
                XCTAssertEqual(k.usage, 0x28)
                XCTAssertEqual(k.modifiers, 0)
                if k.down { out += "[RET]" }
            default: XCTFail("unexpected message \(m)")
            }
        }
        return out
    }

    func testSingleLine() throws {
        let m = try XCTUnwrap(Channel.paste("ls -la ~/Downloads"))
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(render(m), "ls -la ~/Downloads")
    }

    func testLinesGetReturnBetweenWhateverTheLineEnding() throws {
        XCTAssertEqual(render(try XCTUnwrap(Channel.paste("a\nb\r\nc\rd"))), "a[RET]b[RET]c[RET]d")
        // A trailing newline presses Return at the end, like the copied text says.
        XCTAssertEqual(render(try XCTUnwrap(Channel.paste("echo hi\n"))), "echo hi[RET]")
        XCTAssertEqual(render(try XCTUnwrap(Channel.paste("\n\nx"))), "[RET][RET]x")
    }

    func testEveryReturnIsPressedAndReleased() throws {
        let keys = try XCTUnwrap(Channel.paste("a\nb")).compactMap { m -> Bool? in
            if case .key(let k)? = m.kind { return k.down } else { return nil }
        }
        XCTAssertEqual(keys, [true, false])
    }

    func testLongLinesSplitUnderTheTextLimitWithoutBreakingCharacters() throws {
        let line = String(repeating: "ab👍🏽", count: 3000) // 6 UTF-16 units per repeat
        let m = try XCTUnwrap(Channel.paste(line))
        XCTAssertGreaterThan(m.count, 1)
        for msg in m {
            guard case .text(let t)? = msg.kind else { return XCTFail("only text expected") }
            XCTAssertLessThanOrEqual(t.text.utf16.count, ChannelLimits.maxTextUTF16)
            // Every chunk passes validation unchanged (nothing truncated at the host).
            let validated = try XCTUnwrap(ChannelValidator.validate(msg))
            guard case .text(let v)? = validated.kind else { return XCTFail("not text after validation") }
            XCTAssertEqual(v.text, t.text)
        }
        XCTAssertEqual(render(m), line)
    }

    func testTabsAndUnicodeAreKept() throws {
        XCTAssertEqual(render(try XCTUnwrap(Channel.paste("a\tb Grüße ✓ 日本"))), "a\tb Grüße ✓ 日本")
    }

    func testTooLongIsRefused() {
        XCTAssertNil(Channel.paste(String(repeating: "x", count: ChannelLimits.maxPasteUTF16 + 1)))
        XCTAssertNotNil(Channel.paste(String(repeating: "x", count: ChannelLimits.maxPasteUTF16)))
    }
}
