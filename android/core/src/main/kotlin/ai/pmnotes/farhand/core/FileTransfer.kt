package ai.pmnotes.farhand.core

import com.google.protobuf.ByteString
import farhand.v1.Datachannel as D
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

object FileLimits {
    const val CHUNK_BYTES = 64 * 1024
    const val MAX_FILE_BYTES = 16L shl 30
    /** Clipboard images held in memory on a phone or tablet. */
    const val MAX_CLIPBOARD_BYTES = 32L shl 20
    const val FREE_SPACE_MARGIN = 100L shl 20
    const val MAX_CONCURRENT_INCOMING = 8
    const val HIGH_WATER = 1L shl 20
    const val LOW_WATER = 256L shl 10
    const val MAX_REASON = 300
}

object FileName {
    const val FALLBACK = "File"
    const val MAX_LENGTH = 200

    /** Last path component, no control/format characters, no leading dots, bounded length (README §6 Files). */
    fun sanitize(raw: String): String {
        val last = raw.split('/', '\\', ':').lastOrNull().orEmpty()
        val sb = StringBuilder()
        last.codePoints().forEach { cp ->
            when (Character.getType(cp).toByte()) {
                Character.CONTROL, Character.FORMAT, Character.LINE_SEPARATOR, Character.PARAGRAPH_SEPARATOR,
                Character.PRIVATE_USE, Character.UNASSIGNED, Character.SURROGATE -> {}
                else -> sb.appendCodePoint(cp)
            }
        }
        var s = sb.toString().trim().trimStart('.')
        if (s.length > MAX_LENGTH) {
            val dot = s.lastIndexOf('.')
            val ext = if (dot > 0 && s.length - dot - 1 in 1..20) s.substring(dot) else ""
            s = s.take(MAX_LENGTH - ext.length) + ext
        }
        return s.ifEmpty { FALLBACK }
    }
}

/** Something to send: a file the user picked, or bytes (an image for the Mac's clipboard). */
interface FileSource {
    val name: String
    val size: Long
    val mimeType: String
    fun open(): InputStream
}

class BytesSource(override val name: String, private val bytes: ByteArray, override val mimeType: String) : FileSource {
    override val size: Long get() = bytes.size.toLong()
    override fun open(): InputStream = bytes.inputStream()
}

/** Where received files go (the app gives Android's Downloads folder). */
interface IncomingStore {
    /** Free bytes, or null if unknown. */
    fun freeSpace(): Long?
    fun create(name: String, mimeType: String): IncomingFile?
}

interface IncomingFile {
    val output: OutputStream
    /** Makes the file visible under its final name; returns where it went, for the user. */
    fun commit(): String
    fun discard()
}

sealed class FileEvent {
    data class Progress(val id: Int, val name: String, val size: Long, val done: Long, val sending: Boolean, val index: Int, val count: Int) : FileEvent()
    data class Received(val name: String, val location: String, val index: Int, val count: Int) : FileEvent()
    data class ReceivedClipboard(val data: ByteArray, val mimeType: String) : FileEvent()
    data class Sent(val name: String, val index: Int, val count: Int) : FileEvent()
    data class Failed(val name: String, val reason: String, val sending: Boolean, val byPeer: Boolean) : FileEvent()
    data class Notice(val text: String) : FileEvent()
}

/**
 * Files over `fh-f` (README §6 Files): offer, 64 KiB chunks, SHA-256 end echoed back as the confirmation.
 * Clients use odd ids. All methods are synchronized; [schedule] re-runs the pump when the channel drains.
 */
class FileTransfer(
    private val sendMessage: (D.ChannelMessage) -> Boolean,
    private val bufferedAmount: () -> Long,
    private val schedule: (Long, () -> Unit) -> Unit,
    private val events: (FileEvent) -> Unit,
) {
    var incomingStore: IncomingStore? = null
    /** Why an offer is refused, or null to accept it (the client's `HostFileGate`). */
    var refusal: (D.FileOffer) -> String? = { null }

    private class Outgoing(val offer: D.FileOffer, val source: FileSource) {
        var stream: InputStream? = null
        var sent = 0L
        val hasher: MessageDigest = MessageDigest.getInstance("SHA-256")
    }

    private class Incoming(val offer: D.FileOffer, val name: String) {
        var received = 0L
        val hasher: MessageDigest = MessageDigest.getInstance("SHA-256")
        var file: IncomingFile? = null
        var memory: ByteArrayOutputStream? = null
    }

    private var nextId = 1
    private val queued = ArrayDeque<Outgoing>()
    private var current: Outgoing? = null
    private val awaiting = HashMap<Int, D.FileOffer>()
    private val incoming = HashMap<Int, Incoming>()
    private val lastProgress = HashMap<Int, Long>()
    private var pumpScheduled = false
    private var closed = false

    @get:Synchronized val isBusy: Boolean get() = current != null || queued.isNotEmpty() || incoming.isNotEmpty() || awaiting.isNotEmpty()

    private fun owns(id: Int) = id != 0 && id % 2 == 1

    @Synchronized
    fun send(items: List<FileSource>, purpose: D.FilePurpose = D.FilePurpose.FILE_PURPOSE_SAVE) {
        if (closed || items.isEmpty()) return
        items.forEachIndexed { i, src ->
            val offer = D.FileOffer.newBuilder().setId(nextId).setName(src.name).setSize(src.size).setMimeType(src.mimeType)
                .setPurpose(purpose).setIndex(i).setCount(items.size).build()
            nextId += 2
            if (nextId <= 0) nextId = 1
            queued.addLast(Outgoing(offer, src))
        }
        pump()
    }

    private fun startNext(): Boolean {
        while (current == null && queued.isNotEmpty()) {
            val o = queued.removeFirst()
            o.stream = try { o.source.open() } catch (_: Exception) {
                events(FileEvent.Failed(o.offer.name, "Couldn't read the file.", sending = true, byPeer = false)); continue
            }
            if (!sendMessage(D.ChannelMessage.newBuilder().setFileOffer(o.offer).build())) {
                o.stream?.close(); failAll("The connection closed."); return false
            }
            current = o
            report(o.offer, o.offer.name, 0, sending = true, force = true)
        }
        return current != null
    }

    @Synchronized
    private fun pump() {
        if (closed) return
        while (startNext()) {
            if (bufferedAmount() >= FileLimits.HIGH_WATER) return schedulePump()
            val o = current ?: return
            val remaining = o.offer.size - o.sent
            if (remaining == 0L) {
                o.stream?.close()
                current = null
                awaiting[o.offer.id] = o.offer
                report(o.offer, o.offer.name, o.offer.size, sending = true, force = true)
                sendMessage(D.ChannelMessage.newBuilder().setFileEnd(
                    D.FileEnd.newBuilder().setId(o.offer.id).setSha256(ByteString.copyFrom(o.hasher.digest()))).build())
                continue
            }
            val buf = ByteArray(minOf(FileLimits.CHUNK_BYTES.toLong(), remaining).toInt())
            val n = try { readFully(o.stream!!, buf) } catch (_: Exception) { -1 }
            if (n <= 0) { cancelOutgoing("The file changed or couldn't be read while sending.", notifyPeer = true); continue }
            o.hasher.update(buf, 0, n)
            val chunk = D.FileChunk.newBuilder().setId(o.offer.id).setOffset(o.sent).setData(ByteString.copyFrom(buf, 0, n)).build()
            if (!sendMessage(D.ChannelMessage.newBuilder().setFileChunk(chunk).build())) return failAll("The connection closed.")
            o.sent += n
            report(o.offer, o.offer.name, o.sent, sending = true, force = false)
        }
    }

    private fun readFully(s: InputStream, buf: ByteArray): Int {
        var off = 0
        while (off < buf.size) { val r = s.read(buf, off, buf.size - off); if (r < 0) break; off += r }
        return off
    }

    private fun schedulePump() {
        if (pumpScheduled) return
        pumpScheduled = true
        schedule(5) {
            synchronized(this) {
                pumpScheduled = false
                if (bufferedAmount() < FileLimits.LOW_WATER) pump() else schedulePump()
            }
        }
    }

    private fun cancelOutgoing(reason: String, notifyPeer: Boolean, byPeer: Boolean = false) {
        val o = current ?: return
        o.stream?.close()
        current = null
        if (notifyPeer) sendCancel(o.offer.id, reason)
        events(FileEvent.Failed(o.offer.name, reason, sending = true, byPeer = byPeer))
    }

    private fun failAll(reason: String) {
        current?.let { it.stream?.close(); events(FileEvent.Failed(it.offer.name, reason, sending = true, byPeer = false)) }
        current = null
        queued.forEach { events(FileEvent.Failed(it.offer.name, reason, sending = true, byPeer = false)) }
        queued.clear()
    }

    @Synchronized
    fun handle(m: D.ChannelMessage) {
        if (closed) return
        when (m.kindCase) {
            D.ChannelMessage.KindCase.FILE_OFFER -> offer(m.fileOffer)
            D.ChannelMessage.KindCase.FILE_CHUNK -> chunk(m.fileChunk)
            D.ChannelMessage.KindCase.FILE_END -> if (owns(m.fileEnd.id)) confirmed(m.fileEnd) else end(m.fileEnd)
            D.ChannelMessage.KindCase.FILE_CANCEL -> peerCancelled(m.fileCancel)
            else -> {}
        }
    }

    private fun offer(o: D.FileOffer) {
        if (owns(o.id) || o.id == 0 || incoming.containsKey(o.id)) return sendCancel(o.id, "Bad transfer id.")
        val name = FileName.sanitize(o.name)
        refusal(o)?.let { return sendCancel(o.id, it) }
        if (incoming.size >= FileLimits.MAX_CONCURRENT_INCOMING) return sendCancel(o.id, "Too many files at once.")
        val item = Incoming(o, name)
        if (o.purpose == D.FilePurpose.FILE_PURPOSE_CLIPBOARD) {
            if (o.size > FileLimits.MAX_CLIPBOARD_BYTES) return sendCancel(o.id, "That clipboard item is too big.")
            if (incoming.values.any { it.memory != null }) return sendCancel(o.id, "One clipboard item at a time.")
            item.memory = ByteArrayOutputStream()
        } else {
            if (o.size > FileLimits.MAX_FILE_BYTES) return sendCancel(o.id, "That file is too big.")
            val store = incomingStore ?: return sendCancel(o.id, "Files can't be received here.")
            val free = store.freeSpace()
            if (free != null && free < promisedBytes() + o.size + FileLimits.FREE_SPACE_MARGIN) return sendCancel(o.id, "Not enough free space.")
            item.file = store.create(name, o.mimeType) ?: return sendCancel(o.id, "Couldn't save the file.")
        }
        incoming[o.id] = item
        report(o, name, 0, sending = false, force = true)
    }

    private fun promisedBytes(): Long = incoming.values.filter { it.memory == null }.sumOf { it.offer.size - it.received }

    private fun chunk(c: D.FileChunk) {
        val item = incoming[c.id] ?: return
        val data = c.data.toByteArray()
        if (c.offset != item.received || item.received + data.size > item.offer.size) {
            return abortIncoming(c.id, "The file arrived out of order.", notifyPeer = true)
        }
        try {
            item.memory?.write(data) ?: item.file!!.output.write(data)
        } catch (_: Exception) { return abortIncoming(c.id, "Couldn't save the file (storage full?).", notifyPeer = true) }
        item.hasher.update(data)
        item.received += data.size
        report(item.offer, item.name, item.received, sending = false, force = false)
    }

    private fun confirmed(e: D.FileEnd) {
        val o = awaiting.remove(e.id) ?: return
        lastProgress.remove(e.id)
        events(FileEvent.Sent(o.name, o.index, o.count))
    }

    private fun end(e: D.FileEnd) {
        val item = incoming[e.id] ?: return
        if (item.received != item.offer.size || !MessageDigest.isEqual(item.hasher.digest(), e.sha256.toByteArray())) {
            return abortIncoming(e.id, "The file arrived damaged.", notifyPeer = true)
        }
        incoming.remove(e.id); lastProgress.remove(e.id)
        report(item.offer, item.name, item.received, sending = false, force = true)
        item.memory?.let {
            confirm(e)
            events(FileEvent.ReceivedClipboard(it.toByteArray(), item.offer.mimeType))
            return
        }
        val f = item.file ?: return
        try {
            f.output.close()
            val where = f.commit()
            confirm(e)
            events(FileEvent.Received(item.name, where, item.offer.index, item.offer.count))
        } catch (_: Exception) {
            f.discard()
            events(FileEvent.Failed(item.name, "Couldn't save the file.", sending = false, byPeer = false))
        }
    }

    private fun peerCancelled(c: D.FileCancel) {
        val reason = c.reason.take(FileLimits.MAX_REASON)
        when {
            c.id == 0 -> events(FileEvent.Notice(reason.ifEmpty { "Nothing to send." }))
            owns(c.id) -> when {
                current?.offer?.id == c.id -> { cancelOutgoing(reason.ifEmpty { "Cancelled on the other side." }, notifyPeer = false, byPeer = true); pump() }
                awaiting.containsKey(c.id) -> events(FileEvent.Failed(awaiting.remove(c.id)!!.name, reason.ifEmpty { "Not saved on the other side." }, true, true))
                else -> queued.firstOrNull { it.offer.id == c.id }?.let { queued.remove(it); events(FileEvent.Failed(it.offer.name, reason, true, true)) }
            }
            incoming.containsKey(c.id) -> abortIncoming(c.id, reason.ifEmpty { "Cancelled on the other side." }, notifyPeer = false, byPeer = true)
        }
    }

    private fun abortIncoming(id: Int, reason: String, notifyPeer: Boolean, byPeer: Boolean = false) {
        val item = incoming.remove(id) ?: return
        lastProgress.remove(id)
        item.file?.let { runCatching { it.output.close() }; it.discard() }
        if (notifyPeer) sendCancel(id, reason)
        events(FileEvent.Failed(item.name, reason, sending = false, byPeer = byPeer))
    }

    @Synchronized
    fun cancelAll(reason: String = "Cancelled.") {
        current?.let { sendCancel(it.offer.id, reason) }
        cancelOutgoing(reason, notifyPeer = false)
        queued.forEach { events(FileEvent.Failed(it.offer.name, reason, true, false)) }
        queued.clear()
        incoming.keys.toList().forEach { abortIncoming(it, reason, notifyPeer = true) }
    }

    @Synchronized
    fun close() {
        if (closed) return
        closed = true
        current?.stream?.close(); current = null
        queued.clear(); awaiting.clear()
        incoming.values.forEach { i -> i.file?.let { runCatching { it.output.close() }; it.discard() } }
        incoming.clear()
    }

    private fun confirm(e: D.FileEnd) { sendMessage(D.ChannelMessage.newBuilder().setFileEnd(e).build()) }

    private fun sendCancel(id: Int, reason: String) {
        sendMessage(D.ChannelMessage.newBuilder().setFileCancel(D.FileCancel.newBuilder().setId(id).setReason(reason)).build())
    }

    private fun report(o: D.FileOffer, name: String, done: Long, sending: Boolean, force: Boolean) {
        val now = System.currentTimeMillis()
        if (!force && (lastProgress[o.id]?.let { now - it < 200 } == true)) return
        lastProgress[o.id] = now
        events(FileEvent.Progress(o.id, name, o.size, done, sending, o.index, o.count))
    }
}

/**
 * A client takes files only as the answer to its own FileRequest (README §6): SAVE offers within 10 s of the
 * request, the rest of that batch each within 30 s of the previous file; CLIPBOARD as that answer or when the
 * user shares clipboards.
 */
class HostFileGate(private val now: () -> Long = { System.currentTimeMillis() }) {
    companion object { const val ANSWER_WINDOW_MS = 10_000L; const val NEXT_FILE_WINDOW_MS = 30_000L }
    private var requestedAt: Long? = null
    private var batchCount = 0
    private var batchNext = 0
    private var inBatch = false
    private var lastActivity = 0L

    private fun pending(t: Long) = requestedAt?.let { t >= it && t - it <= ANSWER_WINDOW_MS } ?: false

    @Synchronized fun requested() { requestedAt = now() }
    @Synchronized fun answered() { requestedAt = null }
    @Synchronized fun activity() { if (inBatch) lastActivity = now() }

    @Synchronized
    fun refusal(o: D.FileOffer, clipboardShared: Boolean): String? {
        val t = now()
        if (o.purpose == D.FilePurpose.FILE_PURPOSE_CLIPBOARD) {
            if (pending(t)) { requestedAt = null; return null }
            return if (clipboardShared) null else "This device didn't ask for the Mac's clipboard."
        }
        if (inBatch && o.count == batchCount && o.index >= batchNext && o.index < batchCount && t - lastActivity <= NEXT_FILE_WINDOW_MS) {
            if (o.index + 1 < batchCount) batchNext = o.index + 1 else inBatch = false
            lastActivity = t
            return null
        }
        if (!pending(t)) return "This device didn't ask for that file."
        requestedAt = null
        inBatch = o.index + 1 < o.count
        batchCount = o.count; batchNext = o.index + 1
        lastActivity = t
        return null
    }
}
