import Foundation

/// Builders for data-channel messages (protocol README §6).
public enum Channel {
    public static func move(seq: UInt32, x: Float, y: Float) -> FHChannelMessage {
        var m = FHPointerMove()
        m.seq = seq
        m.x = clamp01(x)
        m.y = clamp01(y)
        var c = FHChannelMessage()
        c.pointerMove = m
        return c
    }

    public static func button(_ b: FHMouseButton, down: Bool, x: Float, y: Float, clickCount: UInt32 = 1) -> FHChannelMessage {
        var m = FHPointerButton()
        m.button = b
        m.down = down
        m.x = clamp01(x)
        m.y = clamp01(y)
        m.clickCount = clickCount
        var c = FHChannelMessage()
        c.pointerButton = m
        return c
    }

    public static func scroll(dx: Float, dy: Float, phase: FHScrollPhase) -> FHChannelMessage {
        var m = FHScroll()
        m.dx = dx
        m.dy = dy
        m.phase = phase
        var c = FHChannelMessage()
        c.scroll = m
        return c
    }

    public static func key(usage: UInt32, down: Bool, modifiers: UInt32, isRepeat: Bool = false) -> FHChannelMessage {
        var m = FHKeyEvent()
        m.usage = usage
        m.down = down
        m.modifiers = modifiers
        m.repeat = isRepeat
        var c = FHChannelMessage()
        c.key = m
        return c
    }

    public static func text(_ s: String) -> FHChannelMessage {
        var m = FHTextInput()
        m.text = s
        var c = FHChannelMessage()
        c.text = m
        return c
    }

    public static var releaseAll: FHChannelMessage {
        var c = FHChannelMessage()
        c.releaseAll = FHReleaseAll()
        return c
    }

    public static var keyframeRequest: FHChannelMessage {
        var c = FHChannelMessage()
        c.keyframeRequest = FHKeyframeRequest()
        return c
    }

    public static func end(_ reason: FHEndReason) -> FHChannelMessage {
        var e = FHSessionEnd()
        e.reason = reason
        var c = FHChannelMessage()
        c.end = e
        return c
    }

    public static func clipboard(_ s: String) -> FHChannelMessage {
        var m = FHClipboard()
        m.text = s
        var c = FHChannelMessage()
        c.clipboard = m
        return c
    }

    public static func ping(id: UInt64) -> FHChannelMessage {
        var p = FHLatencyPing()
        p.id = id
        p.sentUs = Clock.nowUs
        var c = FHChannelMessage()
        c.ping = p
        return c
    }

    public static func clamp01(_ v: Float) -> Float { v.isFinite ? min(1, max(0, v)) : 0 }
}

public extension Clock {
    static var nowUs: UInt64 { UInt64(Date().timeIntervalSince1970 * 1_000_000) }
}

/// RFC 1982 serial-number comparison for PointerMove.seq.
public enum Seq {
    public static func isNewer(_ a: UInt32, than b: UInt32) -> Bool {
        let d = a &- b
        return d != 0 && d < 0x8000_0000
    }
}

/// HID usage page 0x07 constants and modifier handling.
public enum HID {
    public static let leftControl: UInt32 = 0xE0
    public static let leftShift: UInt32 = 0xE1
    public static let leftAlt: UInt32 = 0xE2
    public static let leftGUI: UInt32 = 0xE3
    public static let rightControl: UInt32 = 0xE4
    public static let rightShift: UInt32 = 0xE5
    public static let rightAlt: UInt32 = 0xE6
    public static let rightGUI: UInt32 = 0xE7

    public static func isModifier(_ usage: UInt32) -> Bool { (0xE0...0xE7).contains(usage) }

    /// Bit in the boot-protocol modifier byte for a modifier usage.
    public static func modifierBit(_ usage: UInt32) -> UInt32 {
        isModifier(usage) ? 1 << (usage - 0xE0) : 0
    }

    public static func swapCtrlCmd(_ usage: UInt32) -> UInt32 {
        switch usage {
        case 0xE0: 0xE3
        case 0xE3: 0xE0
        case 0xE4: 0xE7
        case 0xE7: 0xE4
        default: usage
        }
    }

    public static func swapCtrlCmdModifiers(_ m: UInt32) -> UInt32 {
        let bit = { (b: UInt32) -> UInt32 in m & b != 0 ? 1 : 0 }
        return (m & 0x66) | (bit(0x01) << 3) | bit(0x08) | (bit(0x10) << 7) | (bit(0x80) << 4)
    }
}

/// Upper bounds for peer-supplied values (security review F-15, F-29). Anything
/// a paired peer sends is checked against these before it reaches CGEvent or
/// libwebrtc, so one malformed message can't trap or stall the host.
public enum ChannelLimits {
    /// Largest data-channel message accepted (clipboard is the biggest legitimate one).
    public static let maxMessageBytes = 1 << 20
    /// TextInput is typed as synthetic key events under the injector lock; keep it bounded.
    public static let maxTextUTF16 = 4096
    /// Clipboard text (UTF-16 units). 256 Ki units is at most 768 KiB of UTF-8, under maxMessageBytes.
    public static let maxClipboardUTF16 = 256 * 1024
    /// Per-event scroll delta in points; real trackpads stay far below this.
    public static let maxScrollDelta: Float = 10_000
    /// macOS only distinguishes single, double and triple clicks.
    public static let maxClickCount: UInt32 = 3
    /// ICE candidate limits: a bundled Farhand session has two m-lines.
    public static let maxMLineIndex: UInt32 = 63
    public static let maxCandidateLength = 2048
    public static let maxPendingCandidates = 128
}

/// One validation step for input arriving from the controlling client
/// (security review F-15 / F-29). Returns the message with values normalized
/// into range, or nil when it must be dropped.
public enum ChannelValidator {
    public static func validate(_ msg: FHChannelMessage) -> FHChannelMessage? {
        var out = msg
        switch msg.kind {
        case .pointerMove(let m)?:
            guard m.x.isFinite, m.y.isFinite else { return nil }
        case .pointerButton(var b)?:
            guard b.x.isFinite, b.y.isFinite, isKnown(b.button) else { return nil }
            b.clickCount = min(max(b.clickCount, 1), ChannelLimits.maxClickCount)
            out.pointerButton = b
        case .scroll(var s)?:
            guard s.dx.isFinite, s.dy.isFinite, isKnown(s.phase) else { return nil }
            s.dx = clampScroll(s.dx)
            s.dy = clampScroll(s.dy)
            out.scroll = s
        case .key(var k)?:
            k.modifiers &= 0xFF
            out.key = k
        case .text(var t)?:
            guard !t.text.isEmpty else { return nil }
            t.text = truncateUTF16(t.text, max: ChannelLimits.maxTextUTF16)
            out.text = t
        case .clipboard(let c)?:
            // A truncated clipboard would paste something the user never copied: drop it.
            guard c.text.utf16.count <= ChannelLimits.maxClipboardUTF16 else { return nil }
        default:
            break
        }
        return out
    }

    public static func isKnown(_ b: FHMouseButton) -> Bool {
        if case .UNRECOGNIZED = b { return false }
        return true
    }

    public static func isKnown(_ p: FHScrollPhase) -> Bool {
        if case .UNRECOGNIZED = p { return false }
        return true
    }

    public static func clampScroll(_ v: Float) -> Float {
        guard v.isFinite else { return 0 }
        return min(ChannelLimits.maxScrollDelta, max(-ChannelLimits.maxScrollDelta, v))
    }

    /// Cuts `s` to at most `max` UTF-16 units on a Character boundary (never splits a surrogate pair).
    public static func truncateUTF16(_ s: String, max: Int) -> String {
        guard s.utf16.count > max else { return s }
        var out = ""
        var used = 0
        for ch in s {
            let n = ch.utf16.count
            if used + n > max { break }
            out.append(ch)
            used += n
        }
        return out
    }

    /// The m-line index as libwebrtc wants it, or nil if out of range (a plain
    /// `Int32(_:)` would trap on values above Int32.max).
    public static func mLineIndex(_ v: UInt32) -> Int32? {
        guard v <= ChannelLimits.maxMLineIndex else { return nil }
        return Int32(exactly: v)
    }
}

/// Peer-chosen device names are shown in security prompts and menus
/// (security review F-03): strip control and bidi/format characters, collapse
/// whitespace and cap the length so a name can't spoof or hide UI text.
public enum PeerName {
    public static let maxLength = 40
    public static let fallback = "Unnamed device"

    public static func sanitize(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true // drops leading whitespace
        for u in raw.unicodeScalars {
            let cat = u.properties.generalCategory
            if u.properties.isWhitespace || cat == .lineSeparator || cat == .paragraphSeparator || cat == .control {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
                continue
            }
            // Format (bidi overrides, zero-width), private-use, unassigned and surrogate code points.
            // ZWJ stays so emoji sequences render as one symbol; it can't reorder text.
            switch cat {
            case .format where u.value != 0x200D: continue
            case .privateUse, .unassigned, .surrogate: continue
            default: break
            }
            scalars.append(u)
            lastWasSpace = false
        }
        // Drop "Zalgo" clusters: one Character stacked with dozens of combining marks.
        var s = String(String(scalars).filter { $0.unicodeScalars.count <= 10 }).trimmingCharacters(in: .whitespaces)
        if s.count > maxLength { s = String(s.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…" }
        return s.isEmpty ? fallback : s
    }
}
