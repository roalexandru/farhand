package ai.pmnotes.farhand.core

import kotlin.math.abs

/**
 * Where the session toolbar floats (the iPhone's FloatingPlacement): a fraction of the free room on each axis, so it
 * survives rotation and folding. Releases near the centre line or the bottom edge snap onto them. Units are whatever
 * the caller measures in (pixels on Android); `margin` and `snap` are given in the same units.
 */
data class FloatingPlacement(val x: Float = 0.5f, val y: Float = 1f) {
    init {
        require(x in 0f..1f && y in 0f..1f)
    }

    /** The item's centre in container coordinates. */
    fun center(cw: Float, ch: Float, iw: Float, ih: Float, margin: Float): Pair<Float, Float> {
        val (xl, xh) = span(cw, iw, margin); val (yl, yh) = span(ch, ih, margin)
        return (xl + (xh - xl) * x) to (yl + (yh - yl) * y)
    }

    companion object {
        val STANDARD = FloatingPlacement()

        private fun span(length: Float, size: Float, margin: Float): Pair<Float, Float> {
            val lo = size / 2 + margin; val hi = length - size / 2 - margin
            return if (hi >= lo) lo to hi else (length / 2) to (length / 2)
        }

        private fun fraction(v: Float, lo: Float, hi: Float): Float =
            if (hi > lo) ((v - lo) / (hi - lo)).coerceIn(0f, 1f) else 0.5f

        /** Safe parse of stored values; anything odd gives the standard placement. */
        fun of(x: Float, y: Float): FloatingPlacement =
            if (x.isFinite() && y.isFinite()) FloatingPlacement(x.coerceIn(0f, 1f), y.coerceIn(0f, 1f)) else STANDARD

        /** The placement for an item released with its centre at (px, py), snapped to the centre line and the bottom. */
        fun released(px: Float, py: Float, cw: Float, ch: Float, iw: Float, ih: Float, margin: Float, snap: Float): FloatingPlacement {
            val (xl, xh) = span(cw, iw, margin); val (yl, yh) = span(ch, ih, margin)
            val cx = px.coerceIn(xl, xh); val cy = py.coerceIn(yl, yh)
            var fx = fraction(cx, xl, xh); var fy = fraction(cy, yl, yh)
            if (abs(cx - (xl + xh) / 2) <= snap) fx = 0.5f
            if (yh - cy <= snap) fy = 1f
            return FloatingPlacement(fx, fy)
        }
    }
}
