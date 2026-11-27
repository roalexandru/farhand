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
