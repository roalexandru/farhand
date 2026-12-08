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

    /// Unlock for a host without `HostFeatures.unlock` (0.1.10 and older): one TextInput per
    /// character (layout-independent, and a secure field takes them one by one), then the
    /// Return key. Such a host types it wherever the focus is, so the client sends it only
    /// while the host reports its lock screen. A host with `HostFeatures.unlock` gets
    /// `unlockMessage` instead and makes that check itself. Nothing keeps or logs either.
    public static func unlock(password: String) -> [FHChannelMessage] {
        password.prefix(ChannelLimits.maxTextUTF16).map { text(String($0)) }
            + [key(usage: 0x28, down: true, modifiers: 0), key(usage: 0x28, down: false, modifiers: 0)]
    }

    /// The Unlock message: the host types `password` and Return only while it shows its
    /// lock screen, and drops it otherwise. Nil when the password is empty or over
    /// `maxUnlockUTF16` (a cut password would be a wrong one).
    public static func unlockMessage(password: String) -> FHChannelMessage? {
        guard !password.isEmpty, password.utf16.count <= ChannelLimits.maxUnlockUTF16 else { return nil }
        var u = FHUnlock()
        u.password = password
        var c = FHChannelMessage()
        c.unlock = u
        return c
    }

    /// Covers (or uncovers) the host's own screen for the rest of the session
    /// (SetPrivacyScreen). Only for a host that says `HostFeatures.privacy_screen`.
    public static func privacyScreen(_ mode: FHPrivacyScreen) -> FHChannelMessage {
        var p = FHSetPrivacyScreen()
        p.mode = mode
        var c = FHChannelMessage()
        c.setPrivacyScreen = p
        return c
    }

    /// Types pasted text into the host's focused app: each line as TextInput (split under
    /// `maxTextUTF16`, never inside a character), with a Return key press between lines, as
    /// typing it would. CRLF and CR count as line breaks. Nil when the text is longer than
    /// `maxPasteUTF16`.
    public static func paste(_ s: String) -> [FHChannelMessage]? {
        guard s.utf16.count <= ChannelLimits.maxPasteUTF16 else { return nil }
        let lines = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        var out: [FHChannelMessage] = []
        for (i, line) in lines.enumerated() {
            if i > 0 { out += [key(usage: 0x28, down: true, modifiers: 0), key(usage: 0x28, down: false, modifiers: 0)] }
            var chunk = ""
            for ch in line {
                if chunk.utf16.count + ch.utf16.count > ChannelLimits.maxTextUTF16 { out.append(text(chunk)); chunk = "" }
                chunk.append(ch)
            }
            if !chunk.isEmpty { out.append(text(chunk)) }
        }
        return out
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

    public static func end(_ reason: FHEndReason, message: String = "") -> FHChannelMessage {
        var e = FHSessionEnd()
        e.reason = reason
        e.message = message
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

    // MARK: Terminal (README §6, Terminal)

    public static func terminalOpen(cols: Int, rows: Int, term: String = TerminalDefaults.term) -> FHChannelMessage {
        var m = FHTerminalOpen()
        m.cols = UInt32(clamping: max(0, cols))
        m.rows = UInt32(clamping: max(0, rows))
        m.term = term
        var c = FHChannelMessage()
        c.terminalOpen = m
        return c
    }

    public static func terminalInput(_ data: Data) -> FHChannelMessage {
        var m = FHTerminalInput()
        m.data = data
        var c = FHChannelMessage()
        c.terminalInput = m
        return c
    }

    /// `data` cut into TerminalInput messages of at most `ChannelLimits.terminalChunkBytes`.
    public static func terminalInputs(_ data: Data) -> [FHChannelMessage] {
        chunks(data, size: ChannelLimits.terminalChunkBytes).map(terminalInput)
    }

    public static func terminalResize(cols: Int, rows: Int) -> FHChannelMessage {
        var m = FHTerminalResize()
        m.cols = UInt32(clamping: max(0, cols))
        m.rows = UInt32(clamping: max(0, rows))
        var c = FHChannelMessage()
        c.terminalResize = m
        return c
    }

    public static func terminalOutput(_ data: Data) -> FHChannelMessage {
        var m = FHTerminalOutput()
        m.data = data
        var c = FHChannelMessage()
        c.terminalOutput = m
        return c
    }

    public static func terminalExit(status: Int32, reason: String = "") -> FHChannelMessage {
        var m = FHTerminalExit()
        m.status = status
        m.reason = reason
        var c = FHChannelMessage()
        c.terminalExit = m
        return c
    }

    public static func chunks(_ data: Data, size: Int) -> [Data] {
        guard data.count > size else { return data.isEmpty ? [] : [data] }
        var out: [Data] = []
        var i = data.startIndex
        while i < data.endIndex {
            let j = data.index(i, offsetBy: size, limitedBy: data.endIndex) ?? data.endIndex
            out.append(data.subdata(in: i..<j))
            i = j
        }
        return out
    }

    public static func clamp01(_ v: Float) -> Float { v.isFinite ? min(1, max(0, v)) : 0 }
}

/// Defaults for terminal sessions (README §6, Terminal).
public enum TerminalDefaults {
    public static let term = "xterm-256color"
    public static let cols = 80
    public static let rows = 24
    /// Shown by the client when the host refuses because the setting is off.
    public static let disabledReason = "Terminal access is turned off on this Mac."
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

extension FHChannelMessage {
    /// File-transfer messages travel only on the files channel, everything else never does.
    public var isFileTransfer: Bool {
        switch kind {
        case .fileOffer?, .fileChunk?, .fileEnd?, .fileCancel?, .fileRequest?: true
        default: false
        }
    }
}

/// Upper bounds for peer-supplied values (security review F-15, F-29). Anything
/// a paired peer sends is checked against these before it reaches CGEvent or
/// libwebrtc, so one malformed message can't trap or stall the host.
public enum ChannelLimits {
    /// Largest data-channel message, sent or accepted: the SCTP max-message-size libwebrtc
    /// negotiates. libwebrtc closes a channel that is handed a bigger message, which would
    /// silently end all input on `fh-r`, so `PeerSession` refuses to send one.
    public static let maxMessageBytes = 256 * 1024
    /// TextInput is typed as synthetic key events under the injector lock; keep it bounded.
    public static let maxTextUTF16 = 4096
    /// Pasted text the client types out as key events (`Channel.paste`); longer text goes
    /// on the clipboard instead.
    public static let maxPasteUTF16 = 64 * 1024
    /// Longest password in an Unlock message.
    public static let maxUnlockUTF16 = 1024
    /// Clipboard text, in UTF-8 bytes (what goes on the wire), with room for the message
    /// framing under maxMessageBytes.
    public static let maxClipboardUTF8 = 240 * 1024

    /// True if `text` fits in one Clipboard message.
    public static func clipboardFits(_ text: String) -> Bool { text.utf8.count <= maxClipboardUTF8 }
    /// Per-event scroll delta in points; real trackpads stay far below this.
    public static let maxScrollDelta: Float = 10_000
    /// macOS only distinguishes single, double and triple clicks.
    public static let maxClickCount: UInt32 = 3
    /// ICE candidate limits: a bundled Farhand session has two m-lines.
    public static let maxMLineIndex: UInt32 = 63
    public static let maxCandidateLength = 2048
    public static let maxPendingCandidates = 128
    /// Largest TerminalInput the host accepts (clients send at most `terminalChunkBytes`).
    public static let maxTerminalInputBytes = 256 * 1024
    /// TerminalInput / TerminalOutput chunk size.
    public static let terminalChunkBytes = 16 * 1024
    /// Terminal size limit per dimension, in cells.
    public static let maxTerminalCells: UInt32 = 1000
    public static let maxTermNameLength = 64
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
        case .unlock(let u)?:
            // A cut password is a wrong password: drop it whole.
            guard !u.password.isEmpty, u.password.utf16.count <= ChannelLimits.maxUnlockUTF16 else { return nil }
        case .setPrivacyScreen(let p)?:
            guard isKnown(p.mode) else { return nil }
        case .setViewport(let v)?:
            guard v.generation <= 255 else { return nil }
            if v.generation == 0 { var c = FHChannelMessage(); c.setViewport = FHSetViewport(); out = c; break }
            guard ViewportGeometry.isValidArea(x: v.x, y: v.y, width: v.width, height: v.height),
                  (64...8192).contains(v.widthPx), (64...8192).contains(v.heightPx) else { return nil }
        case .clipboard(let c)?:
            // A truncated clipboard would paste something the user never copied: drop it.
            guard ChannelLimits.clipboardFits(c.text) else { return nil }
        case .fileOffer(var o)?:
            guard o.name.utf8.count <= FileLimits.maxNameBytes, o.mimeType.utf8.count <= FileLimits.maxMimeBytes, o.count <= 10_000 else { return nil }
            o.name = FileName.sanitize(o.name)
            out.fileOffer = o
        case .fileChunk(let c)?:
            guard !c.data.isEmpty, c.data.count <= FileLimits.chunkBytes else { return nil }
        case .fileCancel(var c)?:
            c.reason = truncateUTF16(c.reason, max: FileLimits.maxReasonUTF16)
            out.fileCancel = c
        case .terminalOpen(var t)?:
            if t.cols == 0 || t.rows == 0 {
                t.cols = UInt32(TerminalDefaults.cols)
                t.rows = UInt32(TerminalDefaults.rows)
            }
            t.cols = min(t.cols, ChannelLimits.maxTerminalCells)
            t.rows = min(t.rows, ChannelLimits.maxTerminalCells)
            t.term = termName(t.term)
            out.terminalOpen = t
        case .terminalInput(let t)?:
            // Truncated input could run half a command: drop it whole.
            guard !t.data.isEmpty, t.data.count <= ChannelLimits.maxTerminalInputBytes else { return nil }
        case .terminalResize(var t)?:
            guard t.cols > 0, t.rows > 0 else { return nil }
            t.cols = min(t.cols, ChannelLimits.maxTerminalCells)
            t.rows = min(t.rows, ChannelLimits.maxTerminalCells)
            out.terminalResize = t
        default:
            break
        }
        return out
    }

    /// The TERM value for the shell: the client's if it is a plain terminfo name, else the default.
    /// It ends up in the shell's environment, so nothing but `[A-Za-z0-9._+-]` gets through.
    public static func termName(_ s: String) -> String {
        let ok = !s.isEmpty && s.utf8.count <= ChannelLimits.maxTermNameLength && s.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || "._+-".unicodeScalars.contains($0)
        }
        return ok ? s : TerminalDefaults.term
    }

    public static func isKnown(_ b: FHMouseButton) -> Bool {
        if case .UNRECOGNIZED = b { return false }
        return true
    }

    public static func isKnown(_ p: FHPrivacyScreen) -> Bool {
        if case .UNRECOGNIZED = p { return false }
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
