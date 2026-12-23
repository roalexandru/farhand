package ai.pmnotes.farhand.core

import com.google.protobuf.ByteString
import farhand.v1.Pairing
import farhand.v1.Signaling
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString.Companion.toByteString
import kotlin.math.min

sealed class SignalingState {
    object Idle : SignalingState()
    object Connecting : SignalingState()
    data class Reconnecting(val attempt: Int) : SignalingState()
    data class Connected(val role: Signaling.Role) : SignalingState()
    /** HTTP 403 or a Kick: not paired, revoked or the pairing window is closed. Final. */
    data class Rejected(val reason: String) : SignalingState()
    object Closed : SignalingState()
}

interface SignalingListener {
    fun onState(state: SignalingState)
    fun onFrame(frame: Signaling.SignalingFrame)
}

/** What a session or a pairing needs from the room connection. */
interface SignalingTransport {
    val state: SignalingState
    var listener: SignalingListener?
    fun start()
    fun stop()
    fun reconnectNow()
    fun relay(toDeviceId: String, payload: ByteArray)
    fun sendPairing(toDeviceId: String, message: Pairing.PairingMessage)
}

/**
 * One room WebSocket (protocol README §3): a ping every 20 s, reconnect with backoff, and outgoing
 * frames held while the socket is down. 403 and any Kick are final; 429 and close code 4008 retry slowly.
 */
class SignalingClient(
    private val api: ApiClient,
    private val hostId: String,
    private val windowToken: ByteArray? = null,
) : SignalingTransport {
    companion object {
        const val FLOOD_CLOSE_CODE = 4008
        const val MAX_BUFFERED = 64
        const val PING_INTERVAL_MS = 20_000L
        /** No frame and no "pong" for this long: the socket is dead without telling us (a NAT dropped it, Wi-Fi to mobile). */
        const val PONG_DEADLINE_MS = 50_000L
        fun reconnectDelayMs(attempt: Int, minMs: Long = 0): Long = maxOf(minMs, min(15_000L, 500L shl min(attempt, 5)))
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lock = Any()
    private var socket: WebSocket? = null
    private var stopped = true
    private var generation = 0
    private var pingJob: Job? = null
    private val buffered = ArrayDeque<ByteArray>()
    @Volatile private var lastReceivedAt = 0L

    @Volatile override var state: SignalingState = SignalingState.Idle
        private set
    override var listener: SignalingListener? = null

    override fun start() {
        synchronized(lock) {
            if (!stopped) return
            stopped = false
        }
        connect(attempt = 0)
    }

    override fun stop() {
        val s: WebSocket?
        synchronized(lock) {
            stopped = true
            generation++
            s = socket
            socket = null
            buffered.clear()
        }
        pingJob?.cancel()
        s?.close(1000, null)
        set(SignalingState.Closed)
    }

    override fun reconnectNow() {
        val s: WebSocket?
        synchronized(lock) {
            if (stopped) return
            generation++
            s = socket
            socket = null
        }
        pingJob?.cancel()
        s?.cancel()
        connect(attempt = 0)
    }

    fun destroy() { stop(); scope.cancel() }

    /** Sends a signed peer message to [toDeviceId] through the room. */
    override fun relay(toDeviceId: String, payload: ByteArray) {
        send(Signaling.SignalingFrame.newBuilder().setRelay(
            Signaling.Relay.newBuilder().setToDeviceId(toDeviceId).setPayload(ByteString.copyFrom(payload))).build())
    }

    override fun sendPairing(toDeviceId: String, message: Pairing.PairingMessage) {
        send(Signaling.SignalingFrame.newBuilder().setPairing(
            Signaling.PairingRelay.newBuilder().setToDeviceId(toDeviceId).setMessage(message)).build())
    }

    private fun send(frame: Signaling.SignalingFrame) {
        val bytes = frame.toByteArray()
        val s: WebSocket?
        synchronized(lock) {
            s = socket.takeIf { state is SignalingState.Connected }
            if (s == null) {
                if (buffered.size >= MAX_BUFFERED) buffered.removeFirst()
                buffered.addLast(bytes)
            }
        }
        s?.send(bytes.toByteString())
    }

    private fun set(s: SignalingState) {
        if (state == s) return
        state = s
        listener?.onState(s)
    }

    private fun connect(attempt: Int, minDelayMs: Long = 0) {
        val gen = synchronized(lock) { generation }
        scope.launch {
            if (attempt > 0 || minDelayMs > 0) {
                set(SignalingState.Reconnecting(attempt))
                delay(reconnectDelayMs(attempt, minDelayMs))
            } else {
                set(SignalingState.Connecting)
            }
            if (!isStale(gen)) open(gen, attempt)
        }
    }

    private fun isStale(gen: Int) = synchronized(lock) { stopped || gen != generation }

    private suspend fun open(gen: Int, attempt: Int) {
        val request = try {
            api.roomRequest(hostId, windowToken)
        } catch (e: Exception) {
            if (e is ApiException && (e.status == 401 || e.status == 403)) {
                synchronized(lock) { stopped = true }
                return set(SignalingState.Rejected("auth"))
            }
            return retry(gen, attempt, 0)
        }
        if (isStale(gen)) return
        val ws = ApiClient.defaultHttp.newBuilder().pingInterval(0, java.util.concurrent.TimeUnit.SECONDS).build()
            .newWebSocket(request, object : WebSocketListener() {
                override fun onMessage(webSocket: WebSocket, bytes: okio.ByteString) {
                    if (isStale(gen)) return
                    lastReceivedAt = System.nanoTime() / 1_000_000
                    val frame = try { Signaling.SignalingFrame.parseFrom(bytes.toByteArray()) } catch (_: Exception) { return }
                    when (frame.kindCase) {
                        Signaling.SignalingFrame.KindCase.WELCOME -> {
                            val flush: List<ByteArray>
                            synchronized(lock) {
                                socket = webSocket
                                flush = buffered.toList().also { buffered.clear() }
                            }
                            set(SignalingState.Connected(frame.welcome.role))
                            startPing(gen, webSocket)
                            flush.forEach { webSocket.send(it.toByteString()) }
                        }
                        Signaling.SignalingFrame.KindCase.KICK -> {
                            // Any kick is final: revoked, or replaced by a newer connection of this device.
                            synchronized(lock) { stopped = true }
                            pingJob?.cancel()
                            set(if (frame.kick.reason == Signaling.KickReason.KICK_REASON_REVOKED) SignalingState.Rejected("revoked") else SignalingState.Closed)
                            webSocket.close(1000, null)
                            return
                        }
                        else -> {}
                    }
                    listener?.onFrame(frame)
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    if (!isStale(gen)) lastReceivedAt = System.nanoTime() / 1_000_000 // "pong"
                }

                /** The server started the close (a deploy, an idle room): finish it, or onClosed never comes and we sit dead. */
                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    webSocket.close(code.takeIf { it in 1000..4999 && it != 1005 && it != 1006 } ?: 1000, null)
                    if (!isStale(gen) && state !is SignalingState.Rejected) retry(gen, attempt + 1, if (code == FLOOD_CLOSE_CODE) 5_000 else 0)
                }

                override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                    if (!isStale(gen) && state !is SignalingState.Rejected) retry(gen, attempt + 1, if (code == FLOOD_CLOSE_CODE) 5_000 else 0)
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    if (isStale(gen)) return
                    when (response?.code) {
                        403 -> {
                            synchronized(lock) { stopped = true }
                            set(SignalingState.Rejected("not_paired"))
                        }
                        429 -> retry(gen, attempt + 1, 5_000)
                        else -> retry(gen, attempt + 1, 0)
                    }
                }
            })
        synchronized(lock) { if (gen == generation) socket = ws else ws.cancel() }
    }

    private fun retry(gen: Int, attempt: Int, minMs: Long) {
        if (isStale(gen)) return
        pingJob?.cancel()
        synchronized(lock) { socket = null; generation++ }
        connect(attempt, minMs)
    }

    private fun startPing(gen: Int, ws: WebSocket) {
        pingJob?.cancel()
        lastReceivedAt = System.nanoTime() / 1_000_000
        pingJob = scope.launch {
            while (isActive && !isStale(gen)) {
                delay(PING_INTERVAL_MS)
                if (isStale(gen)) break
                val silentFor = System.nanoTime() / 1_000_000 - lastReceivedAt
                if (silentFor > PONG_DEADLINE_MS) {
                    // Nothing came back to our pings: drop the socket and reconnect.
                    retry(gen, 1, 0)
                    ws.cancel()
                    break
                }
                synchronized(lock) { socket }?.send("ping")
            }
        }
    }
}
