package ai.pmnotes.farhand.android.data

import ai.pmnotes.farhand.core.FileSource
import ai.pmnotes.farhand.core.IncomingFile
import ai.pmnotes.farhand.core.IncomingStore
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.StatFs
import android.provider.MediaStore
import android.provider.OpenableColumns
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream

/**
 * Files from the Mac go to Downloads/Farhand. On Android 10+ through MediaStore (no storage permission; the file
 * stays pending, so invisible, until it has arrived whole and its hash matched). Older versions use the app's
 * own Downloads folder.
 */
class DownloadsStore(private val context: Context) : IncomingStore {
    override fun freeSpace(): Long? = runCatching {
        StatFs((context.getExternalFilesDir(null) ?: context.filesDir).path).availableBytes
    }.getOrNull()

    override fun create(name: String, mimeType: String): IncomingFile? = if (Build.VERSION.SDK_INT >= 29) mediaStore(name, mimeType) else legacy(name)

    private fun mediaStore(name: String, mimeType: String): IncomingFile? {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, mimeType.ifEmpty { "application/octet-stream" })
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Farhand")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return null
        val out = resolver.openOutputStream(uri) ?: run { resolver.delete(uri, null, null); return null }
        return object : IncomingFile {
            override val output: OutputStream = out
            override fun commit(): String {
                resolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
                return "Downloads/Farhand"
            }
            override fun discard() { runCatching { resolver.delete(uri, null, null) } }
        }
    }

    private fun legacy(name: String): IncomingFile? {
        val dir = File(context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: return null, "Farhand").apply { mkdirs() }
        val part = File(dir, ".farhand-${System.nanoTime()}.part")
        val out = FileOutputStream(part)
        return object : IncomingFile {
            override val output: OutputStream = out
            override fun commit(): String {
                var dest = File(dir, name); var n = 2
                val base = name.substringBeforeLast('.'); val ext = name.substringAfterLast('.', "")
                while (dest.exists()) { dest = File(dir, if (ext.isEmpty()) "$base $n" else "$base $n.$ext"); n++ }
                check(part.renameTo(dest)); return "Farhand's Downloads folder"
            }
            override fun discard() { part.delete() }
        }
    }
}

/** A file the user picked with the system picker. */
class UriSource(private val context: Context, private val uri: Uri) : FileSource {
    override val name: String
    override val size: Long
    override val mimeType: String = context.contentResolver.getType(uri) ?: "application/octet-stream"

    init {
        var n = "File"; var s = -1L
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                c.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 }?.let { n = c.getString(it) ?: n }
                c.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 && !c.isNull(it) }?.let { s = c.getLong(it) }
            }
        }
        name = n; size = s
    }

    override fun open(): InputStream = context.contentResolver.openInputStream(uri) ?: error("unreadable")
}
