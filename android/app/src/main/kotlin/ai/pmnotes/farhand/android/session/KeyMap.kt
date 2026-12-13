package ai.pmnotes.farhand.android.session

import ai.pmnotes.farhand.core.HID
import android.view.KeyEvent

/** Android key codes to USB HID usages (page 0x07), for hardware keyboards. Layout-independent: physical positions. */
object KeyMap {
    fun usage(keyCode: Int): Int? = when (keyCode) {
        in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z -> HID.A + (keyCode - KeyEvent.KEYCODE_A)
        KeyEvent.KEYCODE_0 -> HID.N0
        in KeyEvent.KEYCODE_1..KeyEvent.KEYCODE_9 -> HID.N1 + (keyCode - KeyEvent.KEYCODE_1)
        KeyEvent.KEYCODE_ENTER -> HID.RETURN
        KeyEvent.KEYCODE_ESCAPE -> HID.ESCAPE
        KeyEvent.KEYCODE_DEL -> HID.BACKSPACE
        KeyEvent.KEYCODE_FORWARD_DEL -> HID.DELETE_FORWARD
        KeyEvent.KEYCODE_TAB -> HID.TAB
        KeyEvent.KEYCODE_SPACE -> HID.SPACE
        KeyEvent.KEYCODE_MINUS -> HID.MINUS
        KeyEvent.KEYCODE_EQUALS -> HID.EQUAL
        KeyEvent.KEYCODE_LEFT_BRACKET -> HID.LEFT_BRACKET
        KeyEvent.KEYCODE_RIGHT_BRACKET -> HID.RIGHT_BRACKET
        KeyEvent.KEYCODE_BACKSLASH -> HID.BACKSLASH
        KeyEvent.KEYCODE_SEMICOLON -> HID.SEMICOLON
        KeyEvent.KEYCODE_APOSTROPHE -> HID.QUOTE
        KeyEvent.KEYCODE_GRAVE -> HID.GRAVE
        KeyEvent.KEYCODE_COMMA -> HID.COMMA
        KeyEvent.KEYCODE_PERIOD -> HID.PERIOD
        KeyEvent.KEYCODE_SLASH -> HID.SLASH
        KeyEvent.KEYCODE_CAPS_LOCK -> HID.CAPS_LOCK
        in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12 -> HID.F1 + (keyCode - KeyEvent.KEYCODE_F1)
        KeyEvent.KEYCODE_SYSRQ -> HID.PRINT_SCREEN
        KeyEvent.KEYCODE_INSERT -> HID.INSERT
        KeyEvent.KEYCODE_MOVE_HOME -> HID.HOME
        KeyEvent.KEYCODE_MOVE_END -> HID.END
        KeyEvent.KEYCODE_PAGE_UP -> HID.PAGE_UP
        KeyEvent.KEYCODE_PAGE_DOWN -> HID.PAGE_DOWN
        KeyEvent.KEYCODE_DPAD_RIGHT -> HID.RIGHT
        KeyEvent.KEYCODE_DPAD_LEFT -> HID.LEFT
        KeyEvent.KEYCODE_DPAD_DOWN -> HID.DOWN
        KeyEvent.KEYCODE_DPAD_UP -> HID.UP
        KeyEvent.KEYCODE_NUMPAD_DIVIDE -> HID.KP_DIVIDE
        KeyEvent.KEYCODE_NUMPAD_MULTIPLY -> HID.KP_MULTIPLY
        KeyEvent.KEYCODE_NUMPAD_SUBTRACT -> HID.KP_MINUS
        KeyEvent.KEYCODE_NUMPAD_ADD -> HID.KP_PLUS
        KeyEvent.KEYCODE_NUMPAD_ENTER -> HID.KP_ENTER
        KeyEvent.KEYCODE_NUMPAD_0 -> HID.KP_0
        in KeyEvent.KEYCODE_NUMPAD_1..KeyEvent.KEYCODE_NUMPAD_9 -> HID.KP_1 + (keyCode - KeyEvent.KEYCODE_NUMPAD_1)
        KeyEvent.KEYCODE_NUMPAD_DOT -> HID.KP_DECIMAL
        KeyEvent.KEYCODE_CTRL_LEFT -> HID.LEFT_CONTROL
        KeyEvent.KEYCODE_SHIFT_LEFT -> HID.LEFT_SHIFT
        KeyEvent.KEYCODE_ALT_LEFT -> HID.LEFT_ALT
        KeyEvent.KEYCODE_META_LEFT -> HID.LEFT_GUI
        KeyEvent.KEYCODE_CTRL_RIGHT -> HID.RIGHT_CONTROL
        KeyEvent.KEYCODE_SHIFT_RIGHT -> HID.RIGHT_SHIFT
        KeyEvent.KEYCODE_ALT_RIGHT -> HID.RIGHT_ALT
        KeyEvent.KEYCODE_META_RIGHT -> HID.RIGHT_GUI
        else -> null
    }

    /**
     * "Ctrl as ⌘": PC keyboards have Ctrl where a Mac has ⌘, so Ctrl-C should copy. Swaps Control and Command
     * on this side (the Mac's `swap_ctrl_cmd` does the same for clients that ask it to).
     */
    fun swapCtrlCmd(usage: Int): Int = when (usage) {
        HID.LEFT_CONTROL -> HID.LEFT_GUI
        HID.LEFT_GUI -> HID.LEFT_CONTROL
        HID.RIGHT_CONTROL -> HID.RIGHT_GUI
        HID.RIGHT_GUI -> HID.RIGHT_CONTROL
        else -> usage
    }
}
