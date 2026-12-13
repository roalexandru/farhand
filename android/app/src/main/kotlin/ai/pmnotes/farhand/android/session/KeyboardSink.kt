package ai.pmnotes.farhand.android.session

import ai.pmnotes.farhand.core.HID
import android.content.Context
import android.text.InputType
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager

/** Where typing goes: the Mac's keyboard (screen sessions) or the shell (terminal). */
interface TypingTarget {
    /** Characters the soft keyboard committed (never "\n": that's [enter]). */
    fun text(s: String)
    fun backspace(count: Int)
    fun enter()
    /** A hardware key. True if handled. */
    fun hardwareKey(e: KeyEvent): Boolean
}

/**
 * An invisible view that holds the soft keyboard and talks to the IME directly, so every character goes out once.
 * (A text field that resets after each change re-sent the IME's composing text: fast "hello" went out as
 * "h","he","hel"….) Composition is followed as it changes: only the difference is sent, as text plus Backspace.
 * Suggestions and learning are off: what's typed into a remote Mac (passwords included) never trains the keyboard.
 */
class KeyboardSinkView(context: Context) : View(context) {
    var target: TypingTarget? = null

    init {
        isFocusable = true
        isFocusableInTouchMode = true
    }

    fun showKeyboard() {
        requestFocus()
        (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(this, InputMethodManager.SHOW_IMPLICIT)
    }

    fun hideKeyboard() {
        (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).hideSoftInputFromWindow(windowToken, 0)
    }

    override fun onCheckIsTextEditor() = true

    // Leaving the session or terminal takes the soft keyboard with it.
    override fun onDetachedFromWindow() {
        hideKeyboard()
        super.onDetachedFromWindow()
    }

    override fun onCreateInputConnection(out: EditorInfo): InputConnection {
        out.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        out.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_ACTION_NONE
        out.initialSelStart = 0
        out.initialSelEnd = 0
        return Connection()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        target?.hardwareKey(event) == true || super.dispatchKeyEvent(event)

    private inner class Connection : BaseInputConnection(this@KeyboardSinkView, false) {
        /** What the IME is composing, already sent. */
        private var composing = ""

        private fun replaceComposing(new: String) {
            val t = target ?: return
            var p = 0
            while (p < composing.length && p < new.length && composing[p] == new[p]) p++
            val removed = composing.substring(p)
            if (removed.isNotEmpty()) t.backspace(removed.codePointCount(0, removed.length))
            val added = new.substring(p)
            composing = new
            emit(added)
        }

        private fun emit(s: String) {
            val t = target ?: return
            if (s.isEmpty()) return
            val parts = s.replace("\r\n", "\n").split('\n')
            parts.forEachIndexed { i, part ->
                if (part.isNotEmpty()) t.text(part)
                if (i < parts.size - 1) t.enter()
            }
        }

        override fun setComposingText(text: CharSequence, newCursorPosition: Int): Boolean {
            replaceComposing(text.toString()); return true
        }

        override fun commitText(text: CharSequence, newCursorPosition: Int): Boolean {
            replaceComposing(text.toString())
            composing = ""
            return true
        }

        override fun finishComposingText(): Boolean { composing = ""; return true }

        override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
            if (beforeLength > 0) target?.backspace(beforeLength)
            return true
        }

        override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean =
            deleteSurroundingText(beforeLength, afterLength)

        override fun sendKeyEvent(event: KeyEvent): Boolean {
            if (event.action != KeyEvent.ACTION_DOWN) return true
            when (event.keyCode) {
                KeyEvent.KEYCODE_DEL -> { composing = ""; target?.backspace(1) }
                KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> { composing = ""; target?.enter() }
                else -> {
                    val c = event.unicodeChar
                    if (c != 0) emit(String(Character.toChars(c)))
                }
            }
            return true
        }

        override fun performEditorAction(actionCode: Int): Boolean { composing = ""; target?.enter(); return true }

        // Nothing before the cursor as far as the IME knows: it then sends Backspace as a key, which is what we want.
        override fun getTextBeforeCursor(n: Int, flags: Int): CharSequence = composing.takeLast(n)
        override fun getTextAfterCursor(n: Int, flags: Int): CharSequence = ""
    }
}

/**
 * Screen sessions: soft-keyboard text goes as TextInput (the Mac's own layout applies); with a modifier held on the
 * key strip, a character goes as that key with the modifier instead (⌘ then "c" is ⌘C). Hardware keys go as HID
 * events, except plain printing keys, which go as text so the device's layout is kept. Every key sent down is sent
 * up again, whatever modifiers changed meanwhile (Ctrl+C released Ctrl first used to leave C held).
 */
class MacTypingTarget(private val model: SessionModel, private val ctrlAsCmd: () -> Boolean) : TypingTarget {
    private val down = HashSet<Int>()

    override fun text(s: String) {
        val held = model.sticky
        if (held.isNotEmpty()) {
            for (ch in s) {
                val u = KeyMap.charUsage(ch)
                if (u != null) {
                    val mods = held.toMutableList().apply { if (u.second && HID.LEFT_SHIFT !in this) add(HID.LEFT_SHIFT) }
                    model.tapKey(u.first, mods)
                } else model.type(ch.toString())
            }
            model.clearSticky()
        } else model.type(s)
    }

    override fun backspace(count: Int) {
        val held = model.sticky
        repeat(count) { model.tapKey(HID.BACKSPACE, held.toList()) }
        if (held.isNotEmpty()) model.clearSticky()
    }

    override fun enter() {
        val held = model.sticky
        model.tapKey(HID.RETURN, held.toList())
        if (held.isNotEmpty()) model.clearSticky()
    }

    override fun hardwareKey(e: KeyEvent): Boolean {
        val usage0 = KeyMap.usage(e.keyCode) ?: return false
        val usage = if (ctrlAsCmd()) KeyMap.swapCtrlCmd(usage0) else usage0
        when (e.action) {
            KeyEvent.ACTION_DOWN -> {
                val plain = e.isPrintingKey && !e.isCtrlPressed && !e.isMetaPressed && !e.isAltPressed && model.sticky.isEmpty()
                if (plain && usage !in down) {
                    val c = e.unicodeChar
                    if (c != 0) model.type(String(Character.toChars(c)))
                    return true
                }
                // A modifier held on the key strip applies to the next hardware key too (⌘ on the strip, then C).
                val held = model.sticky
                if (held.isNotEmpty() && HID.modifierBit(usage) == 0) {
                    if (e.repeatCount == 0) model.tapKey(usage, held.toList())
                    model.clearSticky()
                    return true
                }
                down.add(usage)
                model.key(usage, true, repeat = e.repeatCount > 0)
            }
            KeyEvent.ACTION_UP -> if (down.remove(usage)) model.key(usage, false)
        }
        return true
    }

    /** Leaving the screen: nothing stays held on the Mac. */
    fun releaseAll() {
        down.forEach { model.key(it, false) }
        down.clear()
    }
}

/** Terminal: characters as UTF-8, Return as CR, Backspace as DEL, Ctrl+letter as the control character. */
class TerminalTypingTarget(private val model: SessionModel, private val ctrl: () -> Boolean, private val ctrlUsed: () -> Unit) : TypingTarget {
    override fun text(s: String) {
        if (ctrl() && s.length == 1 && s[0].lowercaseChar() in 'a'..'z') {
            model.terminalInput(byteArrayOf((s[0].lowercaseChar() - 'a' + 1).toByte())); ctrlUsed(); return
        }
        model.terminalInput(s.toByteArray(Charsets.UTF_8))
    }

    override fun backspace(count: Int) { model.terminalInput(ByteArray(count) { 0x7F }) }
    override fun enter() { model.terminalInput(byteArrayOf(0x0D)) }

    override fun hardwareKey(e: KeyEvent): Boolean {
        if (e.action != KeyEvent.ACTION_DOWN) return KeyMap.usage(e.keyCode) != null
        val app = model.terminal.applicationCursorKeys
        fun arrow(c: Char) = (if (app) "\u001BO$c" else "\u001B[$c").toByteArray()
        val bytes: ByteArray? = when (e.keyCode) {
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> byteArrayOf(0x0D)
            KeyEvent.KEYCODE_DEL -> byteArrayOf(0x7F)
            KeyEvent.KEYCODE_FORWARD_DEL -> "\u001B[3~".toByteArray()
            KeyEvent.KEYCODE_TAB -> if (e.isShiftPressed) "\u001B[Z".toByteArray() else byteArrayOf(0x09)
            KeyEvent.KEYCODE_ESCAPE -> byteArrayOf(0x1B)
            KeyEvent.KEYCODE_DPAD_UP -> arrow('A')
            KeyEvent.KEYCODE_DPAD_DOWN -> arrow('B')
            KeyEvent.KEYCODE_DPAD_RIGHT -> arrow('C')
            KeyEvent.KEYCODE_DPAD_LEFT -> arrow('D')
            KeyEvent.KEYCODE_MOVE_HOME -> "\u001B[H".toByteArray()
            KeyEvent.KEYCODE_MOVE_END -> "\u001B[F".toByteArray()
            KeyEvent.KEYCODE_PAGE_UP -> "\u001B[5~".toByteArray()
            KeyEvent.KEYCODE_PAGE_DOWN -> "\u001B[6~".toByteArray()
            else -> {
                if (e.isCtrlPressed && e.keyCode in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z) {
                    byteArrayOf((e.keyCode - KeyEvent.KEYCODE_A + 1).toByte())
                } else {
                    val c = e.unicodeChar
                    if (c != 0) String(Character.toChars(c)).toByteArray(Charsets.UTF_8) else null
                }
            }
        }
        if (bytes == null) return false
        if (e.isAltPressed && bytes.size == 1) model.terminalInput(byteArrayOf(0x1B))
        model.terminalInput(bytes)
        return true
    }
}
