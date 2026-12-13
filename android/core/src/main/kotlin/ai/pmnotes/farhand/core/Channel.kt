package ai.pmnotes.farhand.core

import com.google.protobuf.ByteString
import farhand.v1.Datachannel as D
import farhand.v1.Peer

object ChannelLimits {
    /** The SCTP max-message-size libwebrtc negotiates; it closes a channel that is handed a bigger message. */
    const val MAX_MESSAGE_BYTES = 256 * 1024
    const val MAX_TEXT_UTF16 = 4096
    const val MAX_PASTE_UTF16 = 64 * 1024
    const val MAX_UNLOCK_UTF16 = 1024
    const val MAX_CLIPBOARD_UTF8 = 240 * 1024
    const val TERMINAL_CHUNK_BYTES = 16 * 1024
    const val TERMINAL_TERM = "xterm-256color"
}

/** Builders for data-channel messages (protocol README §6). */
object Channel {
    private fun msg(f: D.ChannelMessage.Builder.() -> Unit): D.ChannelMessage = D.ChannelMessage.newBuilder().apply(f).build()
    private fun clamp01(v: Float) = if (v.isNaN()) 0f else v.coerceIn(0f, 1f)

    fun move(seq: Int, x: Float, y: Float) = msg {
        pointerMove = D.PointerMove.newBuilder().setSeq(seq).setX(clamp01(x)).setY(clamp01(y)).build()
    }

    fun button(b: D.MouseButton, down: Boolean, x: Float, y: Float, clickCount: Int = 1) = msg {
        pointerButton = D.PointerButton.newBuilder().setButton(b).setDown(down).setX(clamp01(x)).setY(clamp01(y)).setClickCount(clickCount).build()
    }

    fun scroll(dx: Float, dy: Float, phase: D.ScrollPhase = D.ScrollPhase.SCROLL_PHASE_NONE) = msg {
        scroll = D.Scroll.newBuilder().setDx(dx).setDy(dy).setPhase(phase).build()
    }

    fun key(usage: Int, down: Boolean, modifiers: Int, repeat: Boolean = false) = msg {
        key = D.KeyEvent.newBuilder().setUsage(usage).setDown(down).setModifiers(modifiers).setRepeat(repeat).build()
    }

    fun text(s: String) = msg { text = D.TextInput.newBuilder().setText(s).build() }

    fun unlock(password: String): D.ChannelMessage? =
        if (password.isEmpty() || password.length > ChannelLimits.MAX_UNLOCK_UTF16) null
        else msg { unlock = D.Unlock.newBuilder().setPassword(password).build() }

    fun privacyScreen(mode: D.PrivacyScreen) = msg { setPrivacyScreen = D.SetPrivacyScreen.newBuilder().setMode(mode).build() }

    /** Types pasted text: TextInput per line, Return between. Null if too long to type (put it on the clipboard instead). */
    fun paste(s: String): List<D.ChannelMessage>? {
        if (s.length > ChannelLimits.MAX_PASTE_UTF16) return null
        val out = ArrayList<D.ChannelMessage>()
        val lines = s.replace("\r\n", "\n").replace('\r', '\n').split('\n')
        lines.forEachIndexed { i, line ->
            if (i > 0) out += listOf(key(HID.RETURN, true, 0), key(HID.RETURN, false, 0))
            var start = 0
            while (start < line.length) {
                var end = minOf(line.length, start + ChannelLimits.MAX_TEXT_UTF16)
                // Never split a surrogate pair.
                if (end < line.length && Character.isHighSurrogate(line[end - 1])) end--
                out += text(line.substring(start, end))
                start = end
            }
        }
        return out
    }

    val releaseAll: D.ChannelMessage = msg { releaseAll = D.ReleaseAll.getDefaultInstance() }
    val keyframeRequest: D.ChannelMessage = msg { keyframeRequest = D.KeyframeRequest.getDefaultInstance() }

    fun end(reason: Peer.EndReason, message: String = "") = msg { end = Peer.SessionEnd.newBuilder().setReason(reason).setMessage(message).build() }

    fun clipboard(s: String): D.ChannelMessage? =
        if (s.toByteArray(Charsets.UTF_8).size > ChannelLimits.MAX_CLIPBOARD_UTF8) null
        else msg { clipboard = D.Clipboard.newBuilder().setText(s).build() }

    fun ping(id: Long) = msg { ping = D.LatencyPing.newBuilder().setId(id).setSentUs(System.nanoTime() / 1000).build() }

    fun quality(preset: Peer.QualityPreset) = msg { quality = Peer.VideoQuality.newBuilder().setPreset(preset).build() }

    fun selectDisplay(id: Int) = msg { selectDisplay = D.SelectDisplay.newBuilder().setDisplayId(id).build() }

    fun setResolution(mode: D.DisplayMode) = msg { setResolution = D.SetResolution.newBuilder().setMode(mode).build() }

    fun setViewport(v: D.SetViewport) = msg { setViewport = v }

    // Terminal (README §6)
    fun terminalOpen(cols: Int, rows: Int, term: String = ChannelLimits.TERMINAL_TERM) = msg {
        terminalOpen = D.TerminalOpen.newBuilder().setCols(maxOf(0, cols)).setRows(maxOf(0, rows)).setTerm(term).build()
    }

    fun terminalInput(data: ByteArray) = msg { terminalInput = D.TerminalInput.newBuilder().setData(ByteString.copyFrom(data)).build() }

    fun terminalInputs(data: ByteArray): List<D.ChannelMessage> =
        data.toList().chunked(ChannelLimits.TERMINAL_CHUNK_BYTES).map { terminalInput(it.toByteArray()) }

    fun terminalResize(cols: Int, rows: Int) = msg {
        terminalResize = D.TerminalResize.newBuilder().setCols(maxOf(0, cols)).setRows(maxOf(0, rows)).build()
    }

    fun fileRequest() = msg { fileRequest = D.FileRequest.getDefaultInstance() }

    /** Serialized form, or null if it would exceed what the channel may carry. */
    fun encode(m: D.ChannelMessage): ByteArray? = m.toByteArray().takeIf { it.size <= ChannelLimits.MAX_MESSAGE_BYTES }

    fun decode(bytes: ByteArray): D.ChannelMessage? =
        if (bytes.size > ChannelLimits.MAX_MESSAGE_BYTES) null else try { D.ChannelMessage.parseFrom(bytes) } catch (_: Exception) { null }
}

/** USB HID usages (page 0x07) and the modifier byte, from protocol/test-vectors/hid-usages.json. */
object HID {
    const val A = 4; const val Z = 29
    const val N1 = 30; const val N0 = 39
    const val RETURN = 40; const val ESCAPE = 41; const val BACKSPACE = 42; const val TAB = 43; const val SPACE = 44
    const val MINUS = 45; const val EQUAL = 46; const val LEFT_BRACKET = 47; const val RIGHT_BRACKET = 48; const val BACKSLASH = 49
    const val SEMICOLON = 51; const val QUOTE = 52; const val GRAVE = 53; const val COMMA = 54; const val PERIOD = 55; const val SLASH = 56
    const val CAPS_LOCK = 57; const val F1 = 58; const val F12 = 69
    const val PRINT_SCREEN = 70; const val INSERT = 73; const val HOME = 74; const val PAGE_UP = 75
    const val DELETE_FORWARD = 76; const val END = 77; const val PAGE_DOWN = 78
    const val RIGHT = 79; const val LEFT = 80; const val DOWN = 81; const val UP = 82
    const val KP_DIVIDE = 84; const val KP_MULTIPLY = 85; const val KP_MINUS = 86; const val KP_PLUS = 87; const val KP_ENTER = 88
    const val KP_1 = 89; const val KP_0 = 98; const val KP_DECIMAL = 99
    const val LEFT_CONTROL = 224; const val LEFT_SHIFT = 225; const val LEFT_ALT = 226; const val LEFT_GUI = 227
    const val RIGHT_CONTROL = 228; const val RIGHT_SHIFT = 229; const val RIGHT_ALT = 230; const val RIGHT_GUI = 231

    const val MOD_LCTRL = 1; const val MOD_LSHIFT = 2; const val MOD_LALT = 4; const val MOD_LGUI = 8
    const val MOD_RCTRL = 16; const val MOD_RSHIFT = 32; const val MOD_RALT = 64; const val MOD_RGUI = 128

    fun modifierBit(usage: Int): Int = if (usage in LEFT_CONTROL..RIGHT_GUI) 1 shl (usage - LEFT_CONTROL) else 0
}

/** A host's end message, shown as one line of at most 240 characters with control characters removed. */
object EndMessage {
    fun sanitized(raw: String): String =
        raw.filter { !Character.isISOControl(it) }.trim().take(240)
}
