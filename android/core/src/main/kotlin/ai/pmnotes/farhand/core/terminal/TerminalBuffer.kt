package ai.pmnotes.farhand.core.terminal

/** One screen cell. Colors are 0xAARRGGBB, or [DEFAULT] for the theme's foreground/background. */
data class Cell(
    val ch: Int = ' '.code,
    val fg: Int = DEFAULT,
    val bg: Int = DEFAULT,
    val bold: Boolean = false,
    val underline: Boolean = false,
    val inverse: Boolean = false,
    val italic: Boolean = false,
) {
    companion object { const val DEFAULT = 0 }
}

/**
 * A small xterm-style screen: cursor movement, SGR (16, 256 and true color), erase, scroll regions,
 * insert/delete, alternate screen, scrollback, and the replies a shell needs (cursor position, device
 * attributes). Output arrives as raw bytes; UTF-8 is decoded here.
 */
class TerminalBuffer(cols: Int = 80, rows: Int = 24, private val maxScrollback: Int = 2000) {
    var cols = cols.coerceIn(1, 1000); private set
    var rows = rows.coerceIn(1, 1000); private set
    var cursorX = 0; private set
    var cursorY = 0; private set
    var cursorVisible = true; private set
    var applicationCursorKeys = false; private set
    var bracketedPaste = false; private set
    var title = ""; private set
    val inAltScreen get() = alt != null
    /** Bytes the terminal wants to send back to the shell (cursor reports, attribute queries). */
    var reply: ((ByteArray) -> Unit)? = null
    /** Bumped on every change so a view knows to redraw. */
    @Volatile var version = 0L; private set

    private var screen = blankScreen(this.cols, this.rows)
    private var alt: Array<Array<Cell>>? = null
    private var savedMain: Array<Array<Cell>>? = null
    private val scrollback = ArrayDeque<Array<Cell>>()
    private var pen = Cell()
    private var top = 0
    private var bottom = this.rows - 1
    private var wrapPending = false
    private var savedX = 0
    private var savedY = 0

    private enum class S { GROUND, ESC, CSI, OSC, OSC_ESC, CHARSET }
    private var state = S.GROUND
    private val params = StringBuilder()
    private val osc = StringBuilder()
    private var utf = 0
    private var utfLeft = 0

    private fun blankScreen(c: Int, r: Int) = Array(r) { Array(c) { Cell() } }

    @Synchronized fun scrollbackSize() = scrollback.size

    /** Row [y] counting from the first scrollback line when [y] < scrollbackSize. */
    @Synchronized fun line(y: Int): Array<Cell> {
        val sb = scrollback.size
        return if (y < sb) scrollback[y] else screen[(y - sb).coerceIn(0, rows - 1)]
    }

    @Synchronized fun text(): String = (0 until scrollback.size + rows).joinToString("\n") { y ->
        String(line(y).map { it.ch }.toIntArray(), 0, cols).trimEnd()
    }

    @Synchronized fun screenText(): List<String> = screen.map { r -> String(r.map { it.ch }.toIntArray(), 0, cols).trimEnd() }

    @Synchronized fun resize(newCols: Int, newRows: Int) {
        val c = newCols.coerceIn(1, 1000); val r = newRows.coerceIn(1, 1000)
        if (c == cols && r == rows) return
        val next = blankScreen(c, r)
        // Keep the bottom of the screen: push lines that no longer fit into scrollback.
        val drop = maxOf(0, (cursorY + 1) - r)
        if (alt == null) for (y in 0 until drop) pushScrollback(screen[y])
        for (y in 0 until r) {
            val sy = y + drop
            if (sy < rows) for (x in 0 until minOf(c, cols)) next[y][x] = screen[sy][x]
        }
        screen = next; cols = c; rows = r
        cursorY = (cursorY - drop).coerceIn(0, r - 1); cursorX = cursorX.coerceIn(0, c - 1)
        top = 0; bottom = r - 1; wrapPending = false
        alt?.let { alt = blankScreen(c, r) }
        // The main screen saved while a full-screen program runs must follow the new size too, or
        // leaving that program would restore a screen of the old size (and crash on drawing).
        savedMain?.let { old ->
            val m = blankScreen(c, r)
            for (y in 0 until minOf(r, old.size)) for (x in 0 until minOf(c, old[y].size)) m[y][x] = old[y][x]
            savedMain = m
        }
        savedX = savedX.coerceIn(0, c - 1); savedY = savedY.coerceIn(0, r - 1)
        version++
    }

    @Synchronized fun feed(data: ByteArray, len: Int = data.size) {
        for (i in 0 until len) byte(data[i].toInt() and 0xFF)
        version++
    }

    private fun byte(b: Int) {
        when (state) {
            S.GROUND -> ground(b)
            S.ESC -> esc(b)
            S.CSI -> csi(b)
            S.OSC -> when {
                b == 0x07 -> endOsc()
                b == 0x1B -> state = S.OSC_ESC
                else -> if (osc.length < 512) osc.append(b.toChar())
            }
            S.OSC_ESC -> { if (b == '\\'.code) endOsc() else state = S.GROUND }
            S.CHARSET -> state = S.GROUND
        }
    }

    private fun ground(b: Int) {
        if (utfLeft > 0) {
            if (b and 0xC0 == 0x80) { utf = (utf shl 6) or (b and 0x3F); if (--utfLeft == 0) put(validScalar(utf)) } else { utfLeft = 0; ground(b) }
            return
        }
        when {
            b == 0x1B -> state = S.ESC
            b == 0x07 -> {}
            b == 0x08 -> { cursorX = maxOf(0, cursorX - 1); wrapPending = false }
            b == 0x09 -> { cursorX = minOf(cols - 1, (cursorX / 8 + 1) * 8); wrapPending = false }
            b == 0x0A || b == 0x0B || b == 0x0C -> lineFeed()
            b == 0x0D -> { cursorX = 0; wrapPending = false }
            b < 0x20 || b == 0x7F -> {}
            b < 0x80 -> put(b)
            b and 0xE0 == 0xC0 -> { utf = b and 0x1F; utfLeft = 1 }
            b and 0xF0 == 0xE0 -> { utf = b and 0x0F; utfLeft = 2 }
            b and 0xF8 == 0xF0 -> { utf = b and 0x07; utfLeft = 3 }
        }
    }

    /** Output is untrusted: anything that isn't a Unicode scalar value (too big, or a surrogate) becomes U+FFFD. */
    private fun validScalar(cp: Int) = if (cp > 0x10FFFF || cp in 0xD800..0xDFFF) 0xFFFD else cp

    private fun put(cp: Int) {
        if (wrapPending) { cursorX = 0; lineFeed(); wrapPending = false }
        screen[cursorY][cursorX] = pen.copy(ch = cp)
        if (cursorX == cols - 1) wrapPending = true else cursorX++
    }

    private fun lineFeed() {
        if (cursorY == bottom) scrollUp(1) else if (cursorY < rows - 1) cursorY++
        wrapPending = false
    }

    private fun pushScrollback(row: Array<Cell>) {
        scrollback.addLast(row.copyOf())
        while (scrollback.size > maxScrollback) scrollback.removeFirst()
    }

    private fun scrollUp(n: Int) {
        repeat(n) {
            if (top == 0 && alt == null) pushScrollback(screen[0])
            for (y in top until bottom) screen[y] = screen[y + 1]
            screen[bottom] = Array(cols) { Cell(bg = pen.bg) }
        }
    }

    private fun scrollDown(n: Int) {
        repeat(n) {
            for (y in bottom downTo top + 1) screen[y] = screen[y - 1]
            screen[top] = Array(cols) { Cell(bg = pen.bg) }
        }
    }

    private fun esc(b: Int) {
        state = S.GROUND
        when (b.toChar()) {
            '[' -> { params.setLength(0); state = S.CSI }
            ']' -> { osc.setLength(0); state = S.OSC }
            '(', ')', '*', '+' -> state = S.CHARSET
            '7' -> { savedX = cursorX; savedY = cursorY }
            '8' -> { cursorX = savedX.coerceIn(0, cols - 1); cursorY = savedY.coerceIn(0, rows - 1); wrapPending = false }
            'D' -> lineFeed()
            'E' -> { cursorX = 0; lineFeed() }
            'M' -> if (cursorY == top) scrollDown(1) else cursorY = maxOf(0, cursorY - 1)
            'c' -> reset()
            '=', '>' -> {}
        }
    }

    private fun reset() {
        pen = Cell(); screen = blankScreen(cols, rows); cursorX = 0; cursorY = 0; top = 0; bottom = rows - 1
        alt = null; savedMain = null; cursorVisible = true; applicationCursorKeys = false; bracketedPaste = false
    }

    private fun endOsc() {
        state = S.GROUND
        val s = osc.toString(); val semi = s.indexOf(';')
        if (semi > 0 && (s.substring(0, semi) == "0" || s.substring(0, semi) == "2")) title = s.substring(semi + 1).filter { it >= ' ' }.take(120)
    }

    private fun csi(b: Int) {
        if (b in 0x30..0x3F) { if (params.length < 64) params.append(b.toChar()); return }
        if (b in 0x20..0x2F) return
        state = S.GROUND
        val raw = params.toString()
        val priv = raw.startsWith("?")
        val p = raw.trimStart('?', '>', '=').split(';').map { it.toIntOrNull() }
        fun n(i: Int, def: Int) = p.getOrNull(i)?.takeIf { it > 0 } ?: def
        when (b.toChar()) {
            'A' -> { cursorY = maxOf(top.takeIf { cursorY >= top } ?: 0, cursorY - n(0, 1)); wrapPending = false }
            'B', 'e' -> { cursorY = minOf(if (cursorY <= bottom) bottom else rows - 1, cursorY + n(0, 1)); wrapPending = false }
            'C', 'a' -> { cursorX = minOf(cols - 1, cursorX + n(0, 1)); wrapPending = false }
            'D' -> { cursorX = maxOf(0, cursorX - n(0, 1)); wrapPending = false }
            'E' -> { cursorX = 0; cursorY = minOf(rows - 1, cursorY + n(0, 1)) }
            'F' -> { cursorX = 0; cursorY = maxOf(0, cursorY - n(0, 1)) }
            'G', '`' -> { cursorX = (n(0, 1) - 1).coerceIn(0, cols - 1); wrapPending = false }
            'd' -> { cursorY = (n(0, 1) - 1).coerceIn(0, rows - 1); wrapPending = false }
            'H', 'f' -> { cursorY = (n(0, 1) - 1).coerceIn(0, rows - 1); cursorX = (n(1, 1) - 1).coerceIn(0, cols - 1); wrapPending = false }
            'J' -> eraseDisplay(p.getOrNull(0) ?: 0)
            'K' -> eraseLine(p.getOrNull(0) ?: 0)
            'L' -> if (cursorY in top..bottom) { val s = top; top = cursorY; scrollDown(n(0, 1)); top = s }
            'M' -> if (cursorY in top..bottom) { val s = top; top = cursorY; scrollUp(n(0, 1)); top = s }
            'P' -> { val c = minOf(n(0, 1), cols - cursorX); val row = screen[cursorY]
                for (x in cursorX until cols) row[x] = if (x + c < cols) row[x + c] else Cell(bg = pen.bg) }
            '@' -> { val c = minOf(n(0, 1), cols - cursorX); val row = screen[cursorY]
                for (x in cols - 1 downTo cursorX) row[x] = if (x - c >= cursorX) row[x - c] else Cell(bg = pen.bg) }
            'X' -> for (x in cursorX until minOf(cols, cursorX + n(0, 1))) screen[cursorY][x] = Cell(bg = pen.bg)
            'S' -> scrollUp(n(0, 1))
            'T' -> scrollDown(n(0, 1))
            'r' -> { top = (n(0, 1) - 1).coerceIn(0, rows - 1); bottom = (p.getOrNull(1)?.takeIf { it > 0 } ?: rows).coerceIn(1, rows) - 1
                if (top >= bottom) { top = 0; bottom = rows - 1 }; cursorX = 0; cursorY = 0 }
            'm' -> sgr(p.map { it ?: 0 }.ifEmpty { listOf(0) })
            'h', 'l' -> if (priv) for (m in p) mode(m ?: continue, b == 'h'.code)
            'n' -> if (p.getOrNull(0) == 6) reply?.invoke("\u001B[${cursorY + 1};${cursorX + 1}R".toByteArray())
            'c' -> if (!raw.startsWith(">")) reply?.invoke("\u001B[?62;c".toByteArray())
            's' -> { savedX = cursorX; savedY = cursorY }
            'u' -> { cursorX = savedX.coerceIn(0, cols - 1); cursorY = savedY.coerceIn(0, rows - 1) }
        }
    }

    private fun mode(m: Int, on: Boolean) {
        when (m) {
            1 -> applicationCursorKeys = on
            25 -> cursorVisible = on
            2004 -> bracketedPaste = on
            47, 1047, 1049 -> if (on && alt == null) { savedMain = screen; alt = blankScreen(cols, rows); screen = alt!!; savedX = cursorX; savedY = cursorY }
                else if (!on && alt != null) { screen = savedMain ?: blankScreen(cols, rows); alt = null; savedMain = null; cursorX = savedX.coerceIn(0, cols - 1); cursorY = savedY.coerceIn(0, rows - 1); top = 0; bottom = rows - 1 }
        }
    }

    private fun eraseLine(mode: Int) {
        val row = screen[cursorY]
        val range = when (mode) { 1 -> 0..cursorX; 2 -> 0 until cols; else -> cursorX until cols }
        for (x in range) row[x] = Cell(bg = pen.bg)
    }

    private fun eraseDisplay(mode: Int) {
        when (mode) {
            0 -> { eraseLine(0); for (y in cursorY + 1 until rows) screen[y] = Array(cols) { Cell(bg = pen.bg) } }
            1 -> { eraseLine(1); for (y in 0 until cursorY) screen[y] = Array(cols) { Cell(bg = pen.bg) } }
            2 -> for (y in 0 until rows) screen[y] = Array(cols) { Cell(bg = pen.bg) }
            3 -> scrollback.clear()
        }
    }

    private fun sgr(p: List<Int>) {
        var i = 0
        while (i < p.size) {
            val v = p[i]
            when {
                v == 0 -> pen = Cell()
                v == 1 -> pen = pen.copy(bold = true)
                v == 3 -> pen = pen.copy(italic = true)
                v == 4 -> pen = pen.copy(underline = true)
                v == 7 -> pen = pen.copy(inverse = true)
                v == 22 -> pen = pen.copy(bold = false)
                v == 23 -> pen = pen.copy(italic = false)
                v == 24 -> pen = pen.copy(underline = false)
                v == 27 -> pen = pen.copy(inverse = false)
                v in 30..37 -> pen = pen.copy(fg = palette(v - 30))
                v == 39 -> pen = pen.copy(fg = Cell.DEFAULT)
                v in 40..47 -> pen = pen.copy(bg = palette(v - 40))
                v == 49 -> pen = pen.copy(bg = Cell.DEFAULT)
                v in 90..97 -> pen = pen.copy(fg = palette(v - 90 + 8))
                v in 100..107 -> pen = pen.copy(bg = palette(v - 100 + 8))
                v == 38 || v == 48 -> {
                    val color = when (p.getOrNull(i + 1)) {
                        5 -> { val c = palette(p.getOrNull(i + 2) ?: 0); i += 2; c }
                        2 -> { val c = rgb(p.getOrNull(i + 2) ?: 0, p.getOrNull(i + 3) ?: 0, p.getOrNull(i + 4) ?: 0); i += 4; c }
                        else -> null
                    }
                    if (color != null) pen = if (v == 38) pen.copy(fg = color) else pen.copy(bg = color)
                }
            }
            i++
        }
    }

    companion object {
        private val base16 = intArrayOf(0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
            0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xFFFFFF)
        fun rgb(r: Int, g: Int, b: Int): Int = (0xFF shl 24) or (r.coerceIn(0, 255) shl 16) or (g.coerceIn(0, 255) shl 8) or b.coerceIn(0, 255)
        private fun level(v: Int) = if (v == 0) 0 else 55 + v * 40

        /** xterm 256-color palette. */
        fun palette(i: Int): Int {
            if (i < 16) return (0xFF shl 24) or base16[i.coerceAtLeast(0)]
            if (i < 232) {
                val c = i - 16
                return rgb(level(c / 36), level(c / 6 % 6), level(c % 6))
            }
            val g = 8 + (minOf(i, 255) - 232) * 10
            return rgb(g, g, g)
        }
    }
}
