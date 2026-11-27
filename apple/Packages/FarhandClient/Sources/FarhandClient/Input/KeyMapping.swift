import FarhandCore
import Foundation

/// Platform-neutral keyboard mapping. Works on raw values so it is testable
/// anywhere; the apps feed it NSEvent / UIKey data.
public enum KeyMapping {
    // NSEvent.ModifierFlags device-dependent bits (IOLLEvent.h NX_DEVICE*KEYMASK).
    static let devLCtl: UInt = 0x0000_0001
    static let devLShift: UInt = 0x0000_0002
    static let devRShift: UInt = 0x0000_0004
    static let devLCmd: UInt = 0x0000_0008
    static let devRCmd: UInt = 0x0000_0010
    static let devLAlt: UInt = 0x0000_0020
    static let devRAlt: UInt = 0x0000_0040
    static let devRCtl: UInt = 0x0000_2000
    // Device-independent bits.
    static let shift: UInt = 1 << 17, control: UInt = 1 << 18, option: UInt = 1 << 19, command: UInt = 1 << 20

    /// macOS keyCode (kVK) -> HID usage.
    public static func usage(macKeyCode: UInt16) -> UInt32? { HIDTable.macVKToUsage[macKeyCode] }

    /// NSEvent.modifierFlags.rawValue -> HID boot modifier byte (left/right aware).
    public static func modifiers(macFlags f: UInt) -> UInt32 {
        var m: UInt32 = 0
        let sided: [(UInt, UInt32)] = [(devLCtl, 0x01), (devLShift, 0x02), (devLAlt, 0x04), (devLCmd, 0x08),
                                       (devRCtl, 0x10), (devRShift, 0x20), (devRAlt, 0x40), (devRCmd, 0x80)]
        for (bit, out) in sided where f & bit != 0 { m |= out }
        // Synthetic events may carry only device-independent bits: fall back to the left key.
        if f & control != 0, m & 0x11 == 0 { m |= 0x01 }
        if f & shift != 0, m & 0x22 == 0 { m |= 0x02 }
        if f & option != 0, m & 0x44 == 0 { m |= 0x04 }
        if f & command != 0, m & 0x88 == 0 { m |= 0x08 }
        return m
    }

    /// For a macOS flagsChanged event: the modifier usage and whether it went down.
    public static func modifierTransition(macKeyCode: UInt16, macFlags: UInt) -> (usage: UInt32, down: Bool)? {
        guard let u = usage(macKeyCode: macKeyCode) else { return nil }
        if u == 0x39 { return (u, macFlags & (1 << 16) != 0) } // caps lock: alphaShift flag
        guard HID.isModifier(u) else { return nil }
        return (u, modifiers(macFlags: macFlags) & HID.modifierBit(u) != 0)
    }

    /// UIKeyModifierFlags.rawValue -> HID modifier byte (iOS has no left/right distinction).
    public static func modifiers(iosFlags f: Int) -> UInt32 {
        var m: UInt32 = 0
        if f & (1 << 17) != 0 { m |= 0x02 }  // shift
        if f & (1 << 18) != 0 { m |= 0x01 }  // control
        if f & (1 << 19) != 0 { m |= 0x04 }  // alternate
        if f & (1 << 20) != 0 { m |= 0x08 }  // command
        return m
    }

    /// Usages to press for a modifier byte (left keys), in a stable order.
    public static func usages(forModifiers m: UInt32) -> [UInt32] {
        (0..<8).compactMap { i in m & (1 << i) != 0 ? 0xE0 + UInt32(i) : nil }
    }

    /// Characters on the iOS soft keyboard that are better sent as key events than text.
    public static func softKeyUsage(for text: String) -> UInt32? {
        switch text {
        case "\n", "\r": 0x28
        case "\t": 0x2B
        default: nil
        }
    }

    static let punctuation: [UInt8: UInt32] = [45: 0x2D, 61: 0x2E, 91: 0x2F, 93: 0x30, 92: 0x31, 59: 0x33,
                                               39: 0x34, 96: 0x35, 44: 0x36, 46: 0x37, 47: 0x38, 32: 0x2C]

    /// US-layout usage for a lowercase ASCII character (shortcuts typed with sticky ⌘/⌃).
    public static func usage(forCharacter c: Character) -> UInt32? {
        guard let a = c.asciiValue else { return nil }
        if (97...122).contains(a) { return UInt32(a - 97) + 0x04 }
        if (49...57).contains(a) { return UInt32(a - 49) + 0x1E }
        if a == 48 { return 0x27 }
        return punctuation[a]
    }

    /// Key down + up for a HID usage with optional modifiers held around it.
    public static func tap(usage: UInt32, modifiers: UInt32 = 0) -> [FHChannelMessage] {
        var out: [FHChannelMessage] = []
        var held: UInt32 = 0
        for mu in usages(forModifiers: modifiers) {
            held |= HID.modifierBit(mu)
            out.append(Channel.key(usage: mu, down: true, modifiers: held))
        }
        out.append(Channel.key(usage: usage, down: true, modifiers: held))
        out.append(Channel.key(usage: usage, down: false, modifiers: held))
        for mu in usages(forModifiers: modifiers).reversed() {
            held &= ~HID.modifierBit(mu)
            out.append(Channel.key(usage: mu, down: false, modifiers: held))
        }
        return out
    }
}

/// Sticky ⌘⌥⌃⇧ buttons on the iPhone toolbar. A latched modifier applies to the
/// next key or click, then releases; a locked one (double-tap) stays until tapped again.
public struct StickyModifiers: Equatable, Sendable {
    public enum State: Sendable { case off, latched, locked }
    public private(set) var states: [UInt32: State] = [:]

    public init() {}

    public func state(_ usage: UInt32) -> State { states[usage] ?? .off }

    /// Tap cycles off → latched → locked → off.
    public mutating func tap(_ usage: UInt32) {
        switch state(usage) {
        case .off: states[usage] = .latched
        case .latched: states[usage] = .locked
        case .locked: states[usage] = nil
        }
    }

    public var mask: UInt32 { states.keys.reduce(0) { $0 | HID.modifierBit($1) } }
    public var isEmpty: Bool { states.isEmpty }

    /// Messages that press the active modifiers (before the key/click).
    public func pressMessages() -> [FHChannelMessage] {
        var held: UInt32 = 0
        return KeyMapping.usages(forModifiers: mask).map {
            held |= HID.modifierBit($0)
            return Channel.key(usage: $0, down: true, modifiers: held)
        }
    }

    /// Messages that release the active modifiers; clears latched ones.
    public mutating func releaseMessages() -> [FHChannelMessage] {
        var held = mask
        let msgs = KeyMapping.usages(forModifiers: mask).reversed().map { u -> FHChannelMessage in
            held &= ~HID.modifierBit(u)
            return Channel.key(usage: u, down: false, modifiers: held)
        }
        states = states.filter { $0.value == .locked }
        return msgs
    }

    /// Wrap a key/click so the sticky modifiers apply to it.
    public mutating func wrap(_ messages: [FHChannelMessage]) -> [FHChannelMessage] {
        guard !isEmpty else { return messages }
        return pressMessages() + messages + releaseMessages()
    }
}
