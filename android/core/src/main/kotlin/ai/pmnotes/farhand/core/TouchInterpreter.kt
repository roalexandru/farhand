package ai.pmnotes.farhand.core

import kotlin.math.abs
import kotlin.math.hypot

/** What the touch surface asks the session to do. Positions are normalized to the remote display, origin top-left. */
sealed class TouchAction {
    data class Move(val x: Float, val y: Float) : TouchAction()
    data class Click(val x: Float, val y: Float, val button: Int, val count: Int) : TouchAction()   // button: 0 left, 1 right
    data class ButtonDown(val x: Float, val y: Float, val button: Int, val count: Int) : TouchAction()
    data class ButtonUp(val x: Float, val y: Float, val button: Int) : TouchAction()
    /** Scroll in remote points. Positive dy scrolls content down (finger moving down, natural scrolling). */
    data class Scroll(val dx: Float, val dy: Float, val phase: Int) : TouchAction()   // phase: 1 began, 2 changed, 3 ended
    /** Zoom/pan of the local view (not sent to the Mac). */
    data class Zoom(val scale: Float, val focusX: Float, val focusY: Float) : TouchAction()
    data class Pan(val dx: Float, val dy: Float) : TouchAction()
}

enum class TouchMode { TRACKPAD, DIRECT }

/**
 * Turns raw touches into pointer actions, like the iPhone's trackpad interpreter.
 *
 * Trackpad mode: one finger moves the cursor relatively; a tap clicks at the cursor; tap then press-and-drag
 * drags; two fingers scroll, pinch zooms the view; a two-finger tap right-clicks; press-and-hold right-clicks.
 * Direct mode: the cursor jumps to the finger; taps click there, a drag drags.
 */
class TouchInterpreter(
    var emit: (TouchAction) -> Unit,
    var mode: TouchMode = TouchMode.TRACKPAD,
    /** Remote display size in points; scroll deltas are in these. */
    var remoteWidthPt: Float = 1440f,
    var remoteHeightPt: Float = 900f,
) {
    companion object {
        const val TAP_SLOP_PX = 12f
        const val TAP_MS = 250L
        const val LONG_PRESS_MS = 500L
        const val DOUBLE_TAP_MS = 300L
        const val SCROLL_SLOP_PX = 6f
    }

    private class P(var x: Float, var y: Float, val downX: Float, val downY: Float, val downAt: Long)

    private val pointers = LinkedHashMap<Int, P>()
    var cursorX = 0.5f; private set
    var cursorY = 0.5f; private set
    private var viewW = 1f
    private var viewH = 1f
    private var contentW = 1f   // remote frame as drawn, in px (view size times zoom)
    private var contentH = 1f
    private var lastTapAt = -1L
    private var lastTapX = 0f
    private var lastTapY = 0f
    private var tapCount = 0
    private var dragging = false
    private var moved = false
    private var multiTouch = false
    private var scrolling = false
    private var twoFingerStartDist = 0f
    private var lastDist = 0f
    private var lastCx = 0f
    private var lastCy = 0f
    private var longPressFired = false

    /** [view] is the touch area; [content] is the remote frame as drawn inside it (bigger when zoomed). */
    fun setGeometry(viewW: Float, viewH: Float, contentW: Float = viewW, contentH: Float = viewH) {
        this.viewW = viewW.coerceAtLeast(1f); this.viewH = viewH.coerceAtLeast(1f)
        this.contentW = contentW.coerceAtLeast(1f); this.contentH = contentH.coerceAtLeast(1f)
    }

    fun setCursor(x: Float, y: Float) { cursorX = x.coerceIn(0f, 1f); cursorY = y.coerceIn(0f, 1f) }

    /** [fx], [fy] map a touch to normalized remote coordinates when zoomed (default: the whole view is the frame). */
    var toRemote: (Float, Float) -> Pair<Float, Float> = { x, y -> (x / viewW).coerceIn(0f, 1f) to (y / viewH).coerceIn(0f, 1f) }

    fun down(id: Int, x: Float, y: Float, t: Long) {
        pointers[id] = P(x, y, x, y, t)
        if (pointers.size == 1) {
            moved = false; multiTouch = false; scrolling = false; longPressFired = false
            val isSecondTap = lastTapAt >= 0 && t - lastTapAt <= DOUBLE_TAP_MS && hypot(x - lastTapX, y - lastTapY) < 40f
            tapCount = if (isSecondTap) tapCount + 1 else 1
            if (mode == TouchMode.DIRECT) {
                val (nx, ny) = toRemote(x, y)
                setCursor(nx, ny); emit(TouchAction.Move(cursorX, cursorY))
            }
            if (isSecondTap && mode == TouchMode.TRACKPAD) {
                // Tap, then press and move: drag. Started on the first move.
            }
        } else if (pointers.size == 2) {
            multiTouch = true
            val (a, b) = pointers.values.toList()
            twoFingerStartDist = hypot(a.x - b.x, a.y - b.y); lastDist = twoFingerStartDist
            lastCx = (a.x + b.x) / 2; lastCy = (a.y + b.y) / 2
        }
    }

    fun move(id: Int, x: Float, y: Float, t: Long) {
        val p = pointers[id] ?: return
        val dx = x - p.x; val dy = y - p.y
        p.x = x; p.y = y
        if (pointers.size >= 2) { twoFingers(t); return }
        if (multiTouch) return
        if (!moved && hypot(x - p.downX, y - p.downY) < TAP_SLOP_PX) return
        if (!moved) {
            moved = true
            // Press-and-move right after a tap drags (trackpad), a plain move in direct mode drags too.
            if (tapCount >= 2 || mode == TouchMode.DIRECT) {
                dragging = true
                emit(TouchAction.ButtonDown(cursorX, cursorY, 0, 1))
            }
        }
        if (mode == TouchMode.DIRECT) {
            val (nx, ny) = toRemote(x, y); setCursor(nx, ny)
        } else {
            // Gentle acceleration: fast swipes cover more of the screen.
            val speed = hypot(dx, dy)
            val gain = 1f + (speed / 40f).coerceAtMost(1.5f)
            setCursor(cursorX + dx * gain / contentW, cursorY + dy * gain / contentH)
        }
        emit(TouchAction.Move(cursorX, cursorY))
    }

    /**
     * Several pointers moved in one event: with two fingers down, every position is applied first and the gesture is
     * judged once (one finger at a time made a parallel drag look like a pinch).
     */
    fun moveAll(moves: List<Triple<Int, Float, Float>>, t: Long) {
        if (pointers.size >= 2) {
            var any = false
            for ((id, x, y) in moves) pointers[id]?.let { it.x = x; it.y = y; any = true }
            if (any) twoFingers(t)
        } else moves.forEach { (id, x, y) -> move(id, x, y, t) }
    }

    private fun twoFingers(t: Long) {
        val (a, b) = pointers.values.toList()
        val cx = (a.x + b.x) / 2; val cy = (a.y + b.y) / 2
        val dist = hypot(a.x - b.x, a.y - b.y)
        val pinch = dist - lastDist
        val dcx = cx - lastCx; val dcy = cy - lastCy
        if (abs(pinch) > abs(dcx) + abs(dcy) && lastDist > 0 && abs(dist - twoFingerStartDist) > SCROLL_SLOP_PX) {
            emit(TouchAction.Zoom(dist / lastDist, cx, cy))
            if (scrolling) { scrolling = false; emit(TouchAction.Scroll(0f, 0f, 3)) }
            moved = true
        } else if (hypot(dcx, dcy) > 0.5f) {
            if (!scrolling && hypot(cx - (pointers.values.sumOf { it.downX.toDouble() } / 2).toFloat(),
                    cy - (pointers.values.sumOf { it.downY.toDouble() } / 2).toFloat()) < SCROLL_SLOP_PX) { lastCx = cx; lastCy = cy; lastDist = dist; return }
            if (!scrolling) { scrolling = true; emit(TouchAction.Scroll(0f, 0f, 1)) }
            moved = true
            // Content follows the fingers: finger down = content down = positive dy.
            emit(TouchAction.Scroll(dcx * remoteWidthPt / viewW, dcy * remoteHeightPt / viewH, 2))
        }
        lastDist = dist; lastCx = cx; lastCy = cy
    }

    fun up(id: Int, t: Long) {
        val p = pointers.remove(id) ?: return
        if (multiTouch) {
            if (pointers.isEmpty()) {
                val quick = t - p.downAt <= TAP_MS
                if (scrolling) emit(TouchAction.Scroll(0f, 0f, 3))
                else if (!moved && quick) emit(TouchAction.Click(cursorX, cursorY, 1, 1))   // two-finger tap
                scrolling = false; multiTouch = false
            }
            return
        }
        if (dragging) {
            dragging = false
            emit(TouchAction.ButtonUp(cursorX, cursorY, 0))
            lastTapAt = -1; tapCount = 0
            return
        }
        if (longPressFired) { longPressFired = false; return }
        if (!moved && t - p.downAt <= TAP_MS) {
            emit(TouchAction.Click(cursorX, cursorY, 0, tapCount.coerceIn(1, 3)))
            lastTapAt = t; lastTapX = p.downX; lastTapY = p.downY
        } else {
            lastTapAt = -1; tapCount = 0
        }
    }

    /** Call from a timer while a finger is down; fires the press-and-hold right click. */
    fun tick(t: Long) {
        if (pointers.size != 1 || moved || multiTouch || longPressFired || dragging) return
        val p = pointers.values.first()
        if (t - p.downAt >= LONG_PRESS_MS) {
            longPressFired = true
            emit(TouchAction.Click(cursorX, cursorY, 1, 1))
        }
    }

    fun cancel() {
        if (dragging) emit(TouchAction.ButtonUp(cursorX, cursorY, 0))
        if (scrolling) emit(TouchAction.Scroll(0f, 0f, 3))
        pointers.clear(); dragging = false; scrolling = false; multiTouch = false; moved = false
    }
}
