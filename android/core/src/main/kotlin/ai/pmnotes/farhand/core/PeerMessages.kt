package ai.pmnotes.farhand.core

import com.google.protobuf.ByteString
import farhand.v1.Peer

enum class PeerMessageError(val code: String) {
    MALFORMED("malformed"),
    UNKNOWN_SENDER("unknown_sender"),
    BAD_SIGNATURE("bad_signature"),
    WRONG_RECIPIENT("wrong_recipient"),
    STALE("stale"),
    REPLAY("replay"),
    RATE_LIMITED("rate_limited"),
}

sealed class PeerResult {
    data class Ok(val body: Peer.PeerMessageBody) : PeerResult()
    data class Err(val error: PeerMessageError) : PeerResult()
}

object PeerMessages {
    const val MAX_CLOCK_SKEW_MS = 120_000L

    /** Signs a body; returns the wire bytes of `SignedPeerMessage`. */
    fun sign(body: Peer.PeerMessageBody, identity: DeviceIdentity): ByteArray {
        val bytes = body.toByteArray()
        return Peer.SignedPeerMessage.newBuilder()
            .setBody(ByteString.copyFrom(bytes))
            .setSignature(ByteString.copyFrom(identity.sign(Domain.separated(Domain.PEER, bytes))))
            .build().toByteArray()
    }

    /** A body with a fresh nonce and timestamp; the caller sets exactly one `kind`. */
    fun newBody(from: String, to: String, sessionId: String, nowMs: Long = Clock.nowMs()): Peer.PeerMessageBody.Builder =
        Peer.PeerMessageBody.newBuilder()
            .setFromDeviceId(from)
            .setToDeviceId(to)
            .setSessionId(sessionId)
            .setTimestampMs(nowMs)
            .setNonce(ByteString.copyFrom(Rand.bytes(16)))
}

/**
 * Verifies incoming SignedPeerMessages exactly as protocol README §5 requires, with a replay
 * cache of (sender, nonce) kept for twice the clock-skew window and bounded per sender.
 */
class PeerMessageVerifier(private val receiverId: String, private val notBeforeMs: Long? = null) {
    companion object {
        const val MAX_NONCES_PER_SENDER = 1024
        const val MAX_SENDERS = 256
        const val RETENTION_MS = 2 * PeerMessages.MAX_CLOCK_SKEW_MS
    }

    private class Seen {
        val nonces = HashSet<String>()
        val order = ArrayDeque<Pair<String, Long>>()
        fun prune(cutoff: Long) {
            while (order.isNotEmpty() && order.first().second < cutoff) nonces.remove(order.removeFirst().first)
        }
    }

    private val seen = HashMap<String, Seen>()

    @Synchronized
    fun verify(wire: ByteArray, nowMs: Long = Clock.nowMs(), trustedKey: (String) -> ByteArray?): PeerResult {
        val env = try { Peer.SignedPeerMessage.parseFrom(wire) } catch (_: Exception) { return err(PeerMessageError.MALFORMED) }
        val body = try { Peer.PeerMessageBody.parseFrom(env.body) } catch (_: Exception) { return err(PeerMessageError.MALFORMED) }
        val key = trustedKey(body.fromDeviceId) ?: return err(PeerMessageError.UNKNOWN_SENDER)
        if (!Ed25519.verify(key, Domain.separated(Domain.PEER, env.body.toByteArray()), env.signature.toByteArray())) {
            return err(PeerMessageError.BAD_SIGNATURE)
        }
        if (body.toDeviceId != receiverId) return err(PeerMessageError.WRONG_RECIPIENT)
        val skew = kotlin.math.abs(body.timestampMs - nowMs)
        if (skew > PeerMessages.MAX_CLOCK_SKEW_MS) return err(PeerMessageError.STALE)
        if (notBeforeMs != null && body.timestampMs < notBeforeMs) return err(PeerMessageError.STALE)
        if (body.nonce.size() != 16) return err(PeerMessageError.MALFORMED)

        val cutoff = if (nowMs > RETENTION_MS) nowMs - RETENTION_MS else 0
        val mine = seen.getOrPut(body.fromDeviceId) { Seen() }
        mine.prune(cutoff)
        val nonce = body.nonce.toByteArray().toHex()
        if (nonce in mine.nonces) return err(PeerMessageError.REPLAY, drop = mine.nonces.isEmpty() to body.fromDeviceId)
        if (mine.nonces.size >= MAX_NONCES_PER_SENDER) return err(PeerMessageError.RATE_LIMITED)
        if (seen.size > MAX_SENDERS) {
            seen.values.forEach { it.prune(cutoff) }
            seen.entries.removeAll { it.value.nonces.isEmpty() && it.value !== mine }
            if (seen.size > MAX_SENDERS) {
                if (mine.nonces.isEmpty()) seen.remove(body.fromDeviceId)
                return err(PeerMessageError.RATE_LIMITED)
            }
        }
        mine.nonces.add(nonce)
        mine.order.addLast(nonce to nowMs)
        return PeerResult.Ok(body)
    }

    private fun err(e: PeerMessageError, drop: Pair<Boolean, String>? = null): PeerResult {
        if (drop?.first == true) seen.remove(drop.second)
        return PeerResult.Err(e)
    }
}
