package ai.pmnotes.farhand.android.rtc

import ai.pmnotes.farhand.core.ViewportMarker
import ai.pmnotes.farhand.core.ZoomDetail
import android.content.Context
import android.graphics.SurfaceTexture
import android.os.Handler
import android.os.Looper
import android.view.TextureView
import org.webrtc.EglBase
import org.webrtc.EglRenderer
import org.webrtc.GlRectDrawer
import org.webrtc.VideoFrame
import org.webrtc.VideoSink
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Draws video into a TextureView, so the view can be zoomed, panned and placed like any other view (a SurfaceView
 * ignores those transforms). The picture is stretched to the view: size the view to the picture's shape.
 */
class VideoTextureView(context: Context, name: String) : TextureView(context), TextureView.SurfaceTextureListener, VideoSink {
    private val renderer = EglRenderer(name)
    /** The surface came (back): the last picture is gone until the next frame. */
    var onNeedsFrame: (() -> Unit)? = null

    init {
        surfaceTextureListener = this
        isOpaque = false
        renderer.init(WebRtc.eglBase.eglBaseContext, EglBase.CONFIG_RGBA, GlRectDrawer())
    }

    override fun onSurfaceTextureAvailable(surface: SurfaceTexture, width: Int, height: Int) {
        renderer.createEglSurface(surface)
        onNeedsFrame?.invoke()
    }

    override fun onSurfaceTextureSizeChanged(surface: SurfaceTexture, width: Int, height: Int) { onNeedsFrame?.invoke() }

    override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
        val done = CountDownLatch(1)
        renderer.releaseEglSurface { done.countDown() }
        done.await(1, TimeUnit.SECONDS)
        return true
    }

    override fun onSurfaceTextureUpdated(surface: SurfaceTexture) {}

    override fun onFrame(frame: VideoFrame) = renderer.onFrame(frame)

    fun release() = renderer.release()
}

/**
 * Sits between the video track and the views (README §6, Zoom detail): frames of the whole display go to [whole];
 * frames of an area the host announced carry a marker naming its generation, and go (without the marker strip) to
 * [area], which the screen places over the last whole frame. A frame the size of an area without a valid marker is
 * dropped. Also keeps a small copy of the latest whole frame for the Mac's card (taken at most every 3 s).
 */
class VideoRouter : VideoSink {
    interface Listener {
        /** Main thread. A frame of the whole display was drawn ([width] × [height] after an area, or at a new size). */
        fun onWholeFrame(width: Int, height: Int)
        /** Main thread. The first frame of area [generation] was drawn. */
        fun onAreaFrame(generation: Int, area: ZoomDetail.Area)
        /** Main thread. The very first frame. */
        fun onFirstFrame() {}
    }

    @Volatile var whole: VideoSink? = null
    @Volatile var area: VideoSink? = null
    @Volatile var listener: Listener? = null
    private val main = Handler(Looper.getMainLooper())
    private val areas = ConcurrentHashMap<Int, ZoomDetail.Area>()
    private var lastKind = -1          // -1 nothing yet, 0 whole, else the generation drawn
    private var lastW = 0; private var lastH = 0
    @Volatile private var snapAt = 0L
    @Volatile var snapshot: Snapshot? = null; private set
    @Volatile var frames = 0L; private set

    class Snapshot(val pixels: IntArray, val width: Int, val height: Int)

    fun setArea(generation: Int, a: ZoomDetail.Area) { areas[generation] = a }
    fun removeArea(generation: Int) { areas.remove(generation) }
    fun clearAreas() { areas.clear() }

    override fun onFrame(frame: VideoFrame) {
        val b = frame.buffer
        val w = b.width; val h = b.height
        frames++
        if (frames == 1L) main.post { listener?.onFirstFrame() }
        val sized = areas.entries.filter { it.value.width == w && it.value.height + ViewportMarker.STRIP_ROWS == h }
        if (sized.isNotEmpty()) {
            val g = readMarker(b) ?: return
            val a = areas[g]?.takeIf { it.width == w && it.height + ViewportMarker.STRIP_ROWS == h } ?: return
            val cropped = b.cropAndScale(0, 0, w, a.height, w, a.height)
            val f = VideoFrame(cropped, frame.rotation, frame.timestampNs)
            area?.onFrame(f)
            f.release()
            if (lastKind != g) { lastKind = g; main.post { listener?.onAreaFrame(g, a) } }
            return
        }
        whole?.onFrame(frame)
        if (lastKind != 0 || w != lastW || h != lastH) {
            lastKind = 0; lastW = w; lastH = h
            main.post { listener?.onWholeFrame(w, h) }
        }
        val now = System.currentTimeMillis()
        if (now - snapAt > 3000 && w > 0 && h > 0) {
            snapAt = now
            snapshot = runCatching { small(b, w, h) }.getOrNull() ?: snapshot
        }
    }

    private fun readMarker(b: VideoFrame.Buffer): Int? {
        if (b.width < ViewportMarker.MIN_WIDTH || b.height <= ViewportMarker.STRIP_ROWS) return null
        val strip = b.cropAndScale(0, b.height - ViewportMarker.STRIP_ROWS, ViewportMarker.MIN_WIDTH, ViewportMarker.STRIP_ROWS,
            ViewportMarker.MIN_WIDTH, ViewportMarker.STRIP_ROWS)
        val i420 = strip.toI420()
        strip.release()
        if (i420 == null) return null
        try {
            val y = i420.dataY; val stride = i420.strideY
            val row = (ViewportMarker.STRIP_ROWS / 2) * stride
            return ViewportMarker.readRow { x -> y.get(row + x).toInt() and 0xFF }
        } finally { i420.release() }
    }

    /** At most 320 px wide, as ARGB. */
    private fun small(b: VideoFrame.Buffer, w: Int, h: Int): Snapshot? {
        val sw = minOf(320, w) and 1.inv()
        val sh = maxOf(2, (h.toLong() * sw / w).toInt() and 1.inv())
        val scaled = b.cropAndScale(0, 0, w, h, sw, sh)
        val i = scaled.toI420()
        scaled.release()
        if (i == null) return null
        try {
            val px = IntArray(sw * sh)
            val y = i.dataY; val u = i.dataU; val v = i.dataV
            for (r in 0 until sh) for (c in 0 until sw) {
                val yy = (y.get(r * i.strideY + c).toInt() and 0xFF) - 16
                val uu = (u.get((r / 2) * i.strideU + c / 2).toInt() and 0xFF) - 128
                val vv = (v.get((r / 2) * i.strideV + c / 2).toInt() and 0xFF) - 128
                val cy = 1.164f * yy
                val rr = (cy + 1.793f * vv).toInt().coerceIn(0, 255)
                val gg = (cy - 0.213f * uu - 0.533f * vv).toInt().coerceIn(0, 255)
                val bb = (cy + 2.112f * uu).toInt().coerceIn(0, 255)
                px[r * sw + c] = (0xFF shl 24) or (rr shl 16) or (gg shl 8) or bb
            }
            return Snapshot(px, sw, sh)
        } finally { i.release() }
    }
}
