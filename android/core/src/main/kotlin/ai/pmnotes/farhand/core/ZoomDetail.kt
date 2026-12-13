package ai.pmnotes.farhand.core

import farhand.v1.Datachannel as D
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** A rectangle; normalized (0…1, origin top-left) or in pixels, depending on use. */
data class FRect(val x: Float, val y: Float, val w: Float, val h: Float) {
    val maxX get() = x + w
    val maxY get() = y + h
    val midX get() = x + w / 2
    val midY get() = y + h / 2
    companion object { val UNIT = FRect(0f, 0f, 1f, 1f) }
}

/**
 * Zoom detail (README §6): a frame of an area ends with a 16-row strip whose marker names the
 * area's generation. 20 cells 32 px wide from x = 0: sync 1,0,1,0, the generation's 8 bits (most
 * significant first), then the same bits inverted. 1 = white. The strip is never shown.
 */
object ViewportMarker {
    const val STRIP_ROWS = 16
    const val CELL_WIDTH = 32
    const val CELL_COUNT = 20
    const val MIN_WIDTH = CELL_WIDTH * CELL_COUNT
    private val SYNC = listOf(true, false, true, false)

    fun cells(generation: Int): List<Boolean> {
        require(generation in 1..255) { "generation 0 is the whole display, never marked" }
        val bits = (0 until 8).map { generation and (0x80 shr it) != 0 }
        return SYNC + bits + bits.map { !it }
    }

    /** The generation the cells name, or null if they aren't a marker. */
    fun read(cells: List<Boolean>): Int? {
        if (cells.size != CELL_COUNT || cells.subList(0, 4) != SYNC) return null
        var g = 0
        for (i in 0 until 8) {
            if (cells[4 + i] == cells[12 + i]) return null
            g = (g shl 1) or (if (cells[4 + i]) 1 else 0)
        }
        return if (g == 0) null else g
    }

    /**
     * Reads the marker from one 8-bit luma row through the strip's middle (I420 Y). [row] holds at
     * least [MIN_WIDTH] samples from [offset]. Two samples per cell must agree, so a smeared edge never
     * reads as a bit.
     */
    fun readRow(row: (Int) -> Int): Int? {
        val cells = ArrayList<Boolean>(CELL_COUNT)
        for (i in 0 until CELL_COUNT) {
            val a = row(i * CELL_WIDTH + CELL_WIDTH / 2 - 4) >= 128
            val b = row(i * CELL_WIDTH + CELL_WIDTH / 2 + 4) >= 128
            if (a != b) return null
            cells.add(a)
        }
        return read(cells)
    }
}

/** Checks shared by both ends of zoom detail. */
object ViewportGeometry {
    const val MIN_SIDE = 0.02f
    fun isValidArea(x: Float, y: Float, w: Float, h: Float): Boolean {
        if (!listOf(x, y, w, h).all { it.isFinite() }) return false
        if (x < 0 || y < 0 || w < MIN_SIDE || h < MIN_SIDE || w > 1 || h > 1) return false
        return x + w <= 1.0001f && y + h <= 1.0001f
    }
}

/**
 * The view as zoom detail sees it, all in screen pixels: the view's size, the stream's picture size
 * and where the picture is drawn (letterboxed, zoomed and panned).
 */
data class ZoomView(val viewW: Float, val viewH: Float, val remoteW: Float, val remoteH: Float, val content: FRect) {
    /** Screen pixels per stream pixel. */
    val scale: Float get() = if (remoteW > 0) content.w / remoteW else 1f
}

/**
 * Which area to ask the host to stream (port of the reference client's planner, same constants):
 * only when the host's display has noticeably more pixels where the view looks than the stream
 * brings there, and this screen can show them.
 */
object ZoomDetail {
    data class Area(val rect: FRect, val width: Int, val height: Int) {
        val density: Float get() = if (rect.w > 0) width / rect.w else 0f
    }

    sealed interface Decision {
        data object Whole : Decision
        data object Keep : Decision
        data class Ask(val area: Area) : Decision
    }

    const val ENTER_GAIN = 1.25f
    const val EXIT_GAIN = 1.1f
    const val MARGIN = 1.5f
    const val EDGE = 0.06f
    const val PAN_ROOM = 1.2f
    const val DENSITY_SLACK = 1.3f
    const val MAX_WIDTH = 4096
    const val MAX_PIXELS = 4096 * 2176

    fun gain(v: ZoomView, nativeW: Float): Float {
        if (v.remoteW <= 0 || nativeW <= 0) return 1f
        return min(nativeW / v.remoteW, v.scale)
    }

    /** The part of the display on screen (normalized). */
    fun visible(v: ZoomView): FRect {
        val c = v.content
        if (c.w <= 0 || c.h <= 0) return FRect.UNIT
        val l = max(c.x, 0f); val t = max(c.y, 0f); val r = min(c.maxX, v.viewW); val b = min(c.maxY, v.viewH)
        if (r <= l || b <= t) return FRect.UNIT
        return FRect((l - c.x) / c.w, (t - c.y) / c.h, (r - l) / c.w, (b - t) / c.h)
    }

    fun decide(v: ZoomView, nativeW: Float, nativeH: Float, current: Area?): Decision {
        val g = gain(v, nativeW)
        if (g < (if (current == null) ENTER_GAIN else EXIT_GAIN)) return Decision.Whole
        val shown = visible(v)
        val c = v.content
        val densityX = min(nativeW, c.w)
        val densityY = min(nativeH, c.h)
        if (current != null && current.density > 0) {
            val ratio = densityX / current.density
            val similar = ratio < DENSITY_SLACK && ratio > 1 / DENSITY_SLACK
            if (similar && covers(current.rect, shown)) return Decision.Keep
            val roomX = current.rect.w >= min(1f, shown.w * PAN_ROOM) - 0.0001f
            val roomY = current.rect.h >= min(1f, shown.h * PAN_ROOM) - 0.0001f
            if (similar && roomX && roomY) {
                val r = placed(current.rect.w, current.rect.h, shown)
                return if (r == current.rect) Decision.Keep else Decision.Ask(Area(r, current.width, current.height))
            }
        }
        val sw = max(min(1f, shown.w * MARGIN), ViewportGeometry.MIN_SIDE)
        val sh = max(min(1f, shown.h * MARGIN), ViewportGeometry.MIN_SIDE)
        if (sw >= 0.97f && sh >= 0.97f) return Decision.Whole
        val rect = placed(sw, sh, shown)
        var w = rect.w * densityX; var h = rect.h * densityY
        val s = minOf(1f, MAX_WIDTH / w, sqrt(MAX_PIXELS / (w * h)))
        w *= s; h *= s
        val width = w.toInt() and 1.inv(); val height = h.toInt() and 1.inv()
        if (width < ViewportMarker.MIN_WIDTH / 2 || height < 64) return Decision.Whole
        if (width / rect.w / v.remoteW < EXIT_GAIN) return Decision.Whole
        return Decision.Ask(Area(rect, width, height))
    }

    fun covers(area: FRect, shown: FRect): Boolean {
        val ex = area.w * EDGE; val ey = area.h * EDGE
        val left = if (area.x <= 0.0001f) 0f else area.x + ex
        val top = if (area.y <= 0.0001f) 0f else area.y + ey
        val right = if (area.maxX >= 0.9999f) 1f else area.maxX - ex
        val bottom = if (area.maxY >= 0.9999f) 1f else area.maxY - ey
        return shown.x >= left - 0.0001f && shown.y >= top - 0.0001f && shown.maxX <= right + 0.0001f && shown.maxY <= bottom + 0.0001f
    }

    fun placed(w: Float, h: Float, shown: FRect): FRect {
        fun q(v: Float, side: Float) = min(max(0f, (v * 2048).roundToInt() / 2048f), max(0f, 1 - side))
        return FRect(q(shown.midX - w / 2, w), q(shown.midY - h / 2, h), w, h)
    }
}

/** Runs [block] after [delayMs] on the controller's thread; returns a cancel function. */
fun interface ZoomScheduler { fun after(delayMs: Long, block: () -> Unit): () -> Unit }

/**
 * Zoom detail for one session: asks for the area around what is shown when that brings more detail,
 * tells the renderer which areas the host streams, and gives up for the session if an area never
 * shows. Call everything on one thread (the main thread in the app); [scheduler] runs on it too.
 */
class ZoomDetailController(
    private val send: (D.ChannelMessage) -> Unit,
    private val scheduler: ZoomScheduler,
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    companion object {
        const val FIRST_FRAME_TIMEOUT_MS = 2000L
        const val ANSWER_TIMEOUT_MS = 5000L
        const val SETTLE_MS = 250L
        const val PAN_INTERVAL_MS = 120L
    }

    /** The renderer's side: areas the host announced (by generation), and whether one is expected. */
    interface Renderer {
        fun setArea(generation: Int, area: ZoomDetail.Area)
        fun removeArea(generation: Int)
        fun clearAreas()
    }
    var renderer: Renderer? = null
    var onFirstShown: (() -> Unit)? = null
    var onFallback: (() -> Unit)? = null

    var available = false
        set(v) { field = v; if (!v) stop() }
    var refused = false; private set
    var asked: Pair<Int, ZoomDetail.Area>? = null; private set
    var shown: Int? = null; private set
    private var generation = 0
    private var latest: Triple<ZoomView, Float, Float>? = null
    private var lastAsk = 0L
    private var pending: (() -> Unit)? = null
    private var deadline: (() -> Unit)? = null

    private fun cancelPending() { pending?.invoke(); pending = null }
    private fun cancelDeadline() { deadline?.invoke(); deadline = null }

    fun reset() {
        cancelPending(); cancelDeadline()
        refused = false; asked = null; shown = null; latest = null
        renderer?.clearAreas()
    }

    fun update(v: ZoomView, nativeW: Float, nativeH: Float) {
        latest = Triple(v, nativeW, nativeH)
        if (!available || refused) return
        when (val d = ZoomDetail.decide(v, nativeW, nativeH, asked?.second)) {
            ZoomDetail.Decision.Keep -> cancelPending()
            ZoomDetail.Decision.Whole -> { cancelPending(); if (asked != null) whole() }
            is ZoomDetail.Decision.Ask -> {
                val a = d.area
                val resized = asked?.let { it.second.width != a.width || it.second.height != a.height } ?: true
                val wait = if (resized) SETTLE_MS else {
                    val since = now() - lastAsk
                    if (since >= PAN_INTERVAL_MS) { cancelPending(); ask(a); return }
                    PAN_INTERVAL_MS - since + 1
                }
                cancelPending()
                pending = scheduler.after(wait) {
                    pending = null
                    val l = latest ?: return@after
                    if (!available || refused) return@after
                    val again = ZoomDetail.decide(l.first, l.second, l.third, asked?.second)
                    if (again is ZoomDetail.Decision.Ask) ask(again.area)
                }
            }
        }
    }

    private fun ask(area: ZoomDetail.Area) {
        generation = if (generation == 255) 1 else generation + 1
        val g = generation
        renderer?.removeArea(g)
        asked = g to area
        lastAsk = now()
        send(Channel.setViewport(D.SetViewport.newBuilder().setGeneration(g)
            .setX(area.rect.x).setY(area.rect.y).setWidth(area.rect.w).setHeight(area.rect.h)
            .setWidthPx(area.width).setHeightPx(area.height).build()))
        startDeadline(g, ANSWER_TIMEOUT_MS)
    }

    private fun startDeadline(g: Int, after: Long) {
        cancelDeadline()
        deadline = scheduler.after(after) {
            deadline = null
            if (asked?.first == g && shown != g) fail()
        }
    }

    private fun whole() {
        asked = null
        cancelDeadline()
        send(Channel.setViewport(D.SetViewport.getDefaultInstance()))
    }

    private fun stop() { cancelPending(); if (asked != null) whole() }

    private fun fail() {
        refused = true
        cancelPending()
        whole()
        onFallback?.invoke()
    }

    /** The host's ViewportApplied. */
    fun applied(a: D.ViewportApplied) {
        if (a.generation == 0) {
            if (a.refused) {
                val wasOn = !refused
                refused = true
                cancelPending(); cancelDeadline()
                asked = null
                if (wasOn) onFallback?.invoke()
            } else if (asked != null) hostWentWhole()
            return
        }
        if (a.generation > 255 || !ViewportGeometry.isValidArea(a.x, a.y, a.width, a.height) ||
            a.widthPx !in 64..8192 || a.heightPx !in 16..8192) return
        val area = ZoomDetail.Area(FRect(a.x, a.y, a.width, a.height), a.widthPx, a.heightPx)
        val g = a.generation
        renderer?.setArea(g, area)
        if (asked?.first == g) {
            asked = g to area
            if (shown != g) startDeadline(g, FIRST_FRAME_TIMEOUT_MS)
        }
    }

    /** A frame of area [generation] was drawn. */
    fun areaDrawn(generation: Int) {
        if (shown == null) onFirstShown?.invoke()
        shown = generation
        if (asked?.first == generation) cancelDeadline()
    }

    /** A whole-display frame was drawn. */
    fun wholeDrawn() {
        val a = asked
        if (a != null && shown == a.first) {
            hostWentWhole()
            shown = null
            renderer?.clearAreas()
            return
        }
        if (a != null || shown == null) return
        shown = null
        renderer?.clearAreas()
    }

    private fun hostWentWhole() {
        asked = null
        cancelDeadline(); cancelPending()
        pending = scheduler.after(500) {
            pending = null
            latest?.let { update(it.first, it.second, it.third) }
        }
    }
}
