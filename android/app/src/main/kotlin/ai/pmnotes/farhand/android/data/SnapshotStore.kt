package ai.pmnotes.farhand.android.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.File

/**
 * A small, blurred picture of each Mac's last frame for its card, like the Apple apps' SnapshotStore. A remote
 * screen can show anything, so the stored picture is never the sharp frame: at most 320 px wide and blurred before
 * it touches disk, kept in the cache folder (never backed up), and deleted when the Mac is forgotten or no longer
 * paired, or when "Mac Previews" is turned off.
 */
class SnapshotStore(context: Context) {
    private val dir = File(context.applicationContext.cacheDir, "snapshots")

    companion object {
        const val MAX_WIDTH = 320
        const val BLUR_RADIUS = 6
        private val HEX = Regex("^[0-9a-f]{32}$")

        /** Three box-blur passes (close to a Gaussian), on ARGB pixels. */
        fun blur(px: IntArray, w: Int, h: Int, r: Int) {
            val tmp = IntArray(px.size)
            repeat(3) {
                boxPass(px, tmp, w, h, r, horizontal = true)
                boxPass(tmp, px, w, h, r, horizontal = false)
            }
        }

        private fun boxPass(src: IntArray, dst: IntArray, w: Int, h: Int, r: Int, horizontal: Boolean) {
            val lines = if (horizontal) h else w
            val len = if (horizontal) w else h
            val div = 2 * r + 1
            for (line in 0 until lines) {
                fun at(i: Int): Int {
                    val c = i.coerceIn(0, len - 1)
                    return if (horizontal) src[line * w + c] else src[c * w + line]
                }
                var sr = 0; var sg = 0; var sb = 0
                for (i in -r..r) { val p = at(i); sr += (p shr 16) and 0xFF; sg += (p shr 8) and 0xFF; sb += p and 0xFF }
                for (i in 0 until len) {
                    val o = if (horizontal) line * w + i else i * w + line
                    dst[o] = (0xFF shl 24) or ((sr / div) shl 16) or ((sg / div) shl 8) or (sb / div)
                    val add = at(i + r + 1); val sub = at(i - r)
                    sr += ((add shr 16) and 0xFF) - ((sub shr 16) and 0xFF)
                    sg += ((add shr 8) and 0xFF) - ((sub shr 8) and 0xFF)
                    sb += (add and 0xFF) - (sub and 0xFF)
                }
            }
        }
    }

    private fun file(hostId: String): File? = if (HEX.matches(hostId)) File(dir, "$hostId.jpg") else null

    /** Stores [pixels] (ARGB, already at most [MAX_WIDTH] wide) blurred. */
    fun save(hostId: String, pixels: IntArray, w: Int, h: Int) {
        val f = file(hostId) ?: return
        if (w <= 0 || h <= 0 || pixels.size < w * h) return
        blur(pixels, w, h, BLUR_RADIUS)
        val bmp = Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
        dir.mkdirs()
        val tmp = File(dir, "$hostId.tmp")
        tmp.outputStream().use { bmp.compress(Bitmap.CompressFormat.JPEG, 70, it) }
        bmp.recycle()
        tmp.renameTo(f)
    }

    fun load(hostId: String): Bitmap? = file(hostId)?.takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.path) }
    fun modified(hostId: String): Long = file(hostId)?.lastModified() ?: 0L
    fun remove(hostId: String) { file(hostId)?.delete() }
    fun removeAll() { dir.listFiles()?.forEach { it.delete() } }
    fun prune(keeping: Set<String>) { dir.listFiles()?.forEach { if (it.nameWithoutExtension !in keeping) it.delete() } }
}
