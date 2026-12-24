package ai.pmnotes.farhand.core

import com.google.protobuf.ByteString
import farhand.v1.Datachannel as D
import farhand.v1.Peer
import farhand.v1.Signaling
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.concurrent.Executors

sealed class ClientPhase {
    object Idle : ClientPhase()
    data class Connecting(val stage: String) : ClientPhase()
    object Live : ClientPhase()
    /** The network changed: the last frame stays on screen while the link comes back. */
    object Reconnecting : ClientPhase()
    data class Ended(val reason: Peer.EndReason) : ClientPhase()
    data class Failed(val message: String) : ClientPhase()
}

enum class LinkState { NEW, CONNECTING, CONNECTED, DISCONNECTED, FAILED, CLOSED }

/** What the session needs from the WebRTC stack. The app implements it with libwebrtc. */
interface PeerLink {
    val remoteSdp: String?
    val isConnected: Boolean
    suspend fun makeOffer(iceRestart: Boolean): String
    suspend fun applyAnswer(sdp: String)
    fun addRemoteCandidate(c: Peer.IceCandidate)
    /** False if the channel is not open. [reliable] false = the unordered `fh-u` pointer channel. */
    fun send(bytes: ByteArray, reliable: Boolean = true): Boolean
    fun sendFile(bytes: ByteArray): Boolean
    val filesBufferedAmount: Long
    suspend fun framesDecoded(): Long
    fun close()
}

interface PeerLinkEvents {
    fun onLocalCandidate(c: Peer.IceCandidate)
    fun onLinkState(state: LinkState)
    fun onChannelMessage(m: D.ChannelMessage)
    fun onChannelsOpen()
    fun onReliableChannelClosed()
}

fun interface PeerLinkFactory { fun create(ice: IceConfig, events: PeerLinkEvents): PeerLink }

interface ClientSessionListener {
    fun onPhase(phase: ClientPhase)
    fun onMessage(m: D.ChannelMessage)
    fun onChannelsOpen() {}
    fun onFileEvent(e: FileEvent) {}
}

/**
 * The client's side of a session (protocol README §5): signed offer, answer, trickled ICE, restart on
 * network change, retry when the Mac is busy, and a fresh connection when the Mac app restarted.
 * Everything runs on one thread, so no locks are needed inside.
 */
class ClientSession(
    val host: TrustedHost,
    private val identity: DeviceIdentity,
    private val signaling: SignalingTransport,
    private val iceProvider: suspend () -> IceConfig,
    private val linkFactory: PeerLinkFactory,
    private val listener: ClientSessionListener,
    var options: Peer.SessionOptions = Peer.SessionOptions.getDefaultInstance(),
    dispatcher: CoroutineDispatcher = Executors.newSingleThreadExecutor { Thread(it, "farhand-session").apply { isDaemon = true } }.asCoroutineDispatcher(),
    private val timing: Timing = Timing(),
) : PeerLinkEvents, SignalingListener {
    class Timing(
        val answerTimeoutMs: Long = 10_000,
        val restartGiveUpMs: Long = 30_000,
        val freshGiveUpMs: Long = 20_000,
        val busyRetryDelayMs: Long = 1_500,
        val disconnectGraceMs: Long = 1_000,
        val freshOfferSpacingMs: Long = 1_200,
    )

    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val verifier = PeerMessageVerifier(identity.deviceId)
    private var link: PeerLink? = null
    private var sessionId = SessionId.random()
    private var started = false
    private var offerSent = false
    private var hostOnline = false
    private var iceConfig: IceConfig? = null
    private var answerReceived = false
    private var restarting = false
    private var linkFailed = false
    private var unpairedHint = false
    private var busyRetries = 0
    private var lastOfferAtMs = 0L
    private var pendingLocalCandidates = ArrayList<Peer.IceCandidate>()
    private var answerTimer: Job? = null
    private var restartTimer: Job? = null
    private var statsJob: Job? = null
    private var heartbeatId = 0L
    private var moveSeq = 0
    private var lastFrames: Long? = null
    private var restartAnsweredAtMs: Long? = null
    private var transfer: FileTransfer? = null
    private val fileGate = HostFileGate()
    /** Where received files go; set by the app. */
    @Volatile var incomingStore: IncomingStore? = null

    @Volatile var phase: ClientPhase = ClientPhase.Idle
        private set
    @Volatile var display: Peer.DisplayInfo? = null
        private set
    @Volatile var hostFeatures: D.HostFeatures = D.HostFeatures.getDefaultInstance()
        private set
    @Volatile var endMessage: String = ""
        private set

    private fun setPhase(p: ClientPhase) { if (phase != p) { phase = p; listener.onPhase(p) } }
    private fun post(f: () -> Unit) { scope.launch { f() } }

    // region lifecycle

    fun connect() = post {
        if (started) return@post
        started = true
        unpairedHint = false
        setPhase(ClientPhase.Connecting("Reaching ${host.name}…"))
        signaling.start()
        launchIce()
    }

    private fun launchIce() {
        scope.launch {
            try {
                val ice = iceProvider()
                iceConfig = ice
                tryOffer()
            } catch (e: Exception) {
                fail("Couldn't get network config: ${e.message ?: "unknown error"}")
            }
        }
    }

    fun end() = post { teardown(sendEnd = true, ClientPhase.Ended(Peer.EndReason.END_REASON_USER)) }

    fun reconnect() = post {
        signaling.reconnectNow()
        iceRestart("manual")
    }

    /** Call when the device's network changed (Wi-Fi to mobile data): refresh signaling and restart ICE. */
    fun networkChanged() = post {
        if (!started) return@post
        signaling.reconnectNow()
        if (link != null && answerReceived) iceRestart("path change")
    }

    /**
     * Ends the session if it is still up and only then cancels the scope. Cancelling at once dropped the queued
     * teardown (the signed end and the socket close) when a screen closed right after End.
     */
    fun destroy() {
        scope.launch {
            if (started || link != null) teardown(sendEnd = true, ClientPhase.Ended(Peer.EndReason.END_REASON_USER))
            delay(400) // the signed end leaves, then teardown's own delayed stop has run
            signaling.stop()
            scope.cancel()
        }
    }

    private fun teardown(sendEnd: Boolean, newPhase: ClientPhase) {
        answerTimer?.cancel(); restartTimer?.cancel(); statsJob?.cancel(); statsJob = null
        val l = link
        if (sendEnd && l != null) {
            l.send(Channel.encode(Channel.releaseAll)!!)
            l.send(Channel.encode(Channel.end(Peer.EndReason.END_REASON_USER))!!)
            sendSigned { it.setEnd(Peer.SessionEnd.newBuilder().setReason(Peer.EndReason.END_REASON_USER)) }
        }
        l?.close()
        link = null
        transfer?.close(); transfer = null
        // Give the signed end a moment to leave before closing the socket.
        scope.launch { delay(300); signaling.stop() }
        started = false
        setPhase(newPhase)
    }

    private fun fail(message: String) = post { teardown(sendEnd = false, ClientPhase.Failed(message)) }

    // endregion

    // region input

    fun move(x: Float, y: Float) = post {
        moveSeq++
        link?.send(Channel.encode(Channel.move(moveSeq, x, y))!!, reliable = false)
    }

    fun send(m: D.ChannelMessage) = post {
        val bytes = Channel.encode(m) ?: return@post
        link?.send(bytes)
    }

    fun setQuality(preset: Peer.QualityPreset) {
        options = options.toBuilder().setQuality(Peer.VideoQuality.newBuilder().setPreset(preset)).build()
        send(Channel.quality(preset))
    }

    fun sendFiles(items: List<FileSource>) = post { transfer?.send(items) }

    /** "Send me what is copied on the Mac" (README §6 FileRequest). */
    fun requestHostClipboard() = post {
        val l = link ?: return@post
        if (l.sendFile(Channel.encode(Channel.fileRequest())!!)) fileGate.requested()
    }

    fun cancelTransfers() = post { transfer?.cancelAll() }

    private fun makeTransfer(l: PeerLink): FileTransfer {
        val t = FileTransfer(
            sendMessage = { m -> Channel.encode(m)?.let { l.sendFile(it) } ?: false },
            bufferedAmount = { l.filesBufferedAmount },
            schedule = { ms, f -> scope.launch { delay(ms); f() } },
            events = { e -> listener.onFileEvent(e) },
        )
        t.incomingStore = incomingStore
        // Only what this client asked for: a paired Mac can't fill the device or replace its clipboard at will.
        t.refusal = { offer -> fileGate.refusal(offer, options.clipboardSync) }
        return t
    }

    // endregion

    // region negotiation

    private fun tryOffer() {
        if (!started || link != null || !hostOnline) return
        val ice = iceConfig ?: return
        val role = (signaling.state as? SignalingState.Connected)?.role
        if (role != null && role != Signaling.Role.ROLE_CLIENT) {
            return fail(if (role == Signaling.Role.ROLE_PAIRING_GUEST) serviceSaysNotPaired(host.name) else "Unexpected role")
        }
        val effective = if (options.forceRelay) ice.copy(forceRelay = true) else ice
        options = options.toBuilder().setForceRelay(effective.forceRelay).build()
        val l = linkFactory.create(effective, this)
        link = l
        transfer?.close()
        transfer = makeTransfer(l)
        offerSent = false
        if (phase != ClientPhase.Reconnecting) setPhase(ClientPhase.Connecting("Starting secure session…"))
        scope.launch {
            try {
                val sdp = l.makeOffer(false)
                if (link !== l) return@launch
                sendSigned { it.setOffer(Peer.SessionOffer.newBuilder().setSdp(sdp).setOptions(options)) }
                lastOfferAtMs = Clock.nowMs()
                offerSent = true
                pendingLocalCandidates.forEach { c -> sendSigned { it.setIce(c) } }
                pendingLocalCandidates.clear()
                armAnswerTimer()
            } catch (e: Exception) {
                fail("Couldn't start WebRTC: ${e.message}")
            }
        }
    }

    private fun armAnswerTimer() {
        answerTimer?.cancel()
        answerTimer = scope.launch {
            delay(timing.answerTimeoutMs)
            if (!answerReceived) fail(
                if (unpairedHint) "${host.name} didn't answer. It may no longer have this device paired: if this keeps happening, pair again from the Mac."
                else "${host.name} didn't answer. Is Farhand running there?",
            )
        }
    }

    private fun iceRestart(reason: String) {
        val l = link ?: return
        if (restarting || !answerReceived) return
        restarting = true
        restartAnsweredAtMs = null
        lastFrames = null
        setPhase(ClientPhase.Reconnecting)
        scope.launch {
            try {
                val sdp = l.makeOffer(true)
                sendSigned { it.setOffer(Peer.SessionOffer.newBuilder().setSdp(sdp).setIceRestart(true).setOptions(options)) }
                lastOfferAtMs = Clock.nowMs()
            } catch (_: Exception) { restarting = false }
        }
        restartTimer?.cancel()
        restartTimer = scope.launch {
            delay(timing.restartGiveUpMs)
            if (phase == ClientPhase.Reconnecting) fail("Lost connection to ${host.name}.")
        }
        scheduleRestartCheck()
    }

    private fun scheduleRestartCheck() {
        scope.launch {
            delay(4_000)
            if (phase != ClientPhase.Reconnecting) return@launch
            val answeredAgo = restartAnsweredAtMs?.let { Clock.nowMs() - it }
            if (shouldRetryRestart(answeredAgo, linkFailed)) { restarting = false; iceRestart("retry") } else scheduleRestartCheck()
        }
    }

    private fun recovered(l: PeerLink) {
        if (l !== link) return
        restarting = false
        restartTimer?.cancel()
        setPhase(ClientPhase.Live)
        startStats()
    }

    private fun startStats() {
        if (statsJob != null) return
        statsJob = scope.launch {
            while (true) {
                delay(1_000)
                val l = link ?: continue
                heartbeatId++
                l.send(Channel.encode(Channel.ping(heartbeatId))!!)
                val frames = try { l.framesDecoded() } catch (_: Exception) { continue }
                val prev = lastFrames
                lastFrames = frames
                if (l === link && phase == ClientPhase.Reconnecting && mediaRecovered(prev, frames, l.isConnected)) recovered(l)
            }
        }
    }

    private fun reconnectFresh(old: PeerLink) {
        if (old !== link || !started) return
        setPhase(ClientPhase.Reconnecting)
        restartTimer?.cancel(); answerTimer?.cancel()
        restarting = false
        old.close(); link = null
        pendingLocalCandidates.clear()
        sessionId = SessionId.random()
        // The restarted host counted the restart offer as a session offer; keep this one past its 1 s spacing.
        val wait = maxOf(0L, timing.freshOfferSpacingMs - (Clock.nowMs() - lastOfferAtMs))
        scope.launch { delay(wait); tryOffer() }
        restartTimer = scope.launch {
            delay(timing.freshGiveUpMs)
            if (phase == ClientPhase.Reconnecting) fail("Lost the connection to ${host.name}.")
        }
    }

    private fun retryAfterBusy() {
        answerTimer?.cancel()
        restarting = false
        link?.close(); link = null
        pendingLocalCandidates.clear()
        sessionId = SessionId.random()
        scope.launch { delay(timing.busyRetryDelayMs); tryOffer() }
    }

    private fun sendSigned(build: (Peer.PeerMessageBody.Builder) -> Unit) {
        val b = PeerMessages.newBody(identity.deviceId, host.deviceId, sessionId)
        build(b)
        signaling.relay(host.deviceId, PeerMessages.sign(b.build(), identity))
    }

    // endregion

    // region signaling input

    init { signaling.listener = this }

    override fun onState(state: SignalingState) { post { handleState(state) } }
    override fun onFrame(frame: Signaling.SignalingFrame) { post { handleFrame(frame) } }

    private fun handleState(state: SignalingState) {
        when (state) {
            is SignalingState.Rejected -> fail(if (state.reason == "revoked") serviceSaysRemoved(host.name) else serviceSaysNotPaired(host.name))
            is SignalingState.Reconnecting -> if (phase is ClientPhase.Connecting) setPhase(ClientPhase.Connecting("Reaching ${host.name}…"))
            else -> {}
        }
    }

    private fun handleFrame(frame: Signaling.SignalingFrame) {
        when (frame.kindCase) {
            Signaling.SignalingFrame.KindCase.WELCOME -> {
                hostOnline = frame.welcome.hostOnline
                if (!hostOnline && link == null) setPhase(ClientPhase.Connecting("Waiting for ${host.name} to come online…"))
                tryOffer()
            }
            Signaling.SignalingFrame.KindCase.PRESENCE -> if (frame.presence.peer.deviceId == host.deviceId) {
                hostOnline = frame.presence.online
                tryOffer()
            }
            Signaling.SignalingFrame.KindCase.RELAY -> handleRelay(frame.relay)
            else -> {}
        }
    }

    private fun handleRelay(relay: Signaling.Relay) {
        val result = verifier.verify(relay.payload.toByteArray()) { id -> if (id == host.deviceId) host.ed25519 else null }
        val body = (result as? PeerResult.Ok)?.body ?: return
        if (body.fromDeviceId != relay.fromDeviceId) return
        // Only messages for the session this client started. An empty id is no wildcard.
        if (body.sessionId != sessionId) {
            if (body.sessionId.isEmpty() && body.kindCase == Peer.PeerMessageBody.KindCase.REJECT &&
                body.reject.reason == Peer.RejectReason.REJECT_REASON_NOT_PAIRED) unpairedHint = true
            return
        }
        when (body.kindCase) {
            Peer.PeerMessageBody.KindCase.ANSWER -> {
                val l = link ?: return
                val a = body.answer
                busyRetries = 0
                if (!answerReceived) {
                    answerReceived = true
                    answerTimer?.cancel()
                    if (a.hasDisplay()) display = a.display
                    setPhase(ClientPhase.Connecting(if (options.terminalOnly) "Opening terminal…" else "Connecting video…"))
                }
                val isRestart = restarting
                if (isRestart) restartAnsweredAtMs = Clock.nowMs()
                if (isRestart && hostRestarted(l.remoteSdp, a.sdp)) return reconnectFresh(l)
                scope.launch {
                    try {
                        l.applyAnswer(a.sdp)
                        // An ICE restart on a link that never dropped makes no new "connected" event.
                        if (isRestart && l.isConnected) recovered(l)
                    } catch (e: Exception) { fail("Bad answer from host: ${e.message}") }
                }
            }
            Peer.PeerMessageBody.KindCase.ICE -> link?.addRemoteCandidate(body.ice)
            Peer.PeerMessageBody.KindCase.REJECT -> {
                val r = body.reject
                if (r.reason == Peer.RejectReason.REJECT_REASON_BUSY && busyRetries < 2) { busyRetries++; return retryAfterBusy() }
                fail(describeReject(r))
            }
            Peer.PeerMessageBody.KindCase.END -> {
                endMessage = EndMessage.sanitized(body.end.message)
                teardown(sendEnd = false, ClientPhase.Ended(body.end.reason))
            }
            else -> {}
        }
    }

    // endregion

    // region PeerLinkEvents

    override fun onLocalCandidate(c: Peer.IceCandidate) = post {
        if (offerSent) sendSigned { it.setIce(c) } else pendingLocalCandidates.add(c)
    }

    override fun onLinkState(state: LinkState) = post {
        val l = link ?: return@post
        when (state) {
            LinkState.CONNECTED -> { linkFailed = false; recovered(l) }
            LinkState.DISCONNECTED -> scope.launch {
                delay(timing.disconnectGraceMs)
                if (link === l && phase == ClientPhase.Live) iceRestart("disconnected")
            }
            LinkState.FAILED -> { linkFailed = true; iceRestart("failed") }
            LinkState.CLOSED -> if (phase == ClientPhase.Live) teardown(false, ClientPhase.Ended(Peer.EndReason.END_REASON_UNSPECIFIED))
            else -> {}
        }
    }

    override fun onChannelMessage(m: D.ChannelMessage) {
        post {
            when (m.kindCase) {
                D.ChannelMessage.KindCase.END -> {
                    endMessage = EndMessage.sanitized(m.end.message)
                    teardown(false, ClientPhase.Ended(m.end.reason))
                    return@post
                }
                D.ChannelMessage.KindCase.DISPLAY -> display = m.display
                D.ChannelMessage.KindCase.HOST_FEATURES -> hostFeatures = m.hostFeatures
                D.ChannelMessage.KindCase.FILE_OFFER, D.ChannelMessage.KindCase.FILE_CHUNK,
                D.ChannelMessage.KindCase.FILE_END, D.ChannelMessage.KindCase.FILE_CANCEL -> {
                    when (m.kindCase) {
                        D.ChannelMessage.KindCase.FILE_CHUNK, D.ChannelMessage.KindCase.FILE_END -> fileGate.activity()
                        D.ChannelMessage.KindCase.FILE_CANCEL -> if (m.fileCancel.id == 0) fileGate.answered()
                        else -> {}
                    }
                    transfer?.handle(m)
                    return@post
                }
                else -> {}
            }
            listener.onMessage(m)
        }
    }

    override fun onChannelsOpen() { post { listener.onChannelsOpen() } }

    override fun onReliableChannelClosed() = post {
        val l = link ?: return@post
        if (phase == ClientPhase.Live || phase == ClientPhase.Reconnecting) reconnectFresh(l)
    }

    // endregion

    companion object {
        fun dtlsFingerprint(sdp: String): String? =
            sdp.lineSequence().map { it.trim() }.firstOrNull { it.startsWith("a=fingerprint:") }?.lowercase()

        /** A changed DTLS fingerprint on an ICE restart means the Mac app restarted: its channels are gone. */
        fun hostRestarted(previousSdp: String?, answerSdp: String): Boolean {
            val old = previousSdp?.let(::dtlsFingerprint) ?: return false
            val new = dtlsFingerprint(answerSdp) ?: return false
            return old != new
        }

        fun shouldRetryRestart(answeredAgoMs: Long?, linkFailed: Boolean): Boolean {
            if (linkFailed) return true
            return answeredAgoMs == null || answeredAgoMs >= 8_000
        }

        fun mediaRecovered(previousFrames: Long?, frames: Long, linkConnected: Boolean): Boolean =
            linkConnected && previousFrames != null && frames > previousFrames

        fun serviceSaysRemoved(host: String) =
            "The Farhand service reports that this device was removed from $host. If you didn't remove it, try again later."

        fun serviceSaysNotPaired(host: String) =
            "The Farhand service reports that this device isn't paired with $host. If it should be, try again later."

        fun describeReject(r: Peer.SessionReject): String = when (r.reason) {
            Peer.RejectReason.REJECT_REASON_NOT_PAIRED -> "This device is no longer paired. Pair again from the Mac."
            Peer.RejectReason.REJECT_REASON_HOST_PAUSED -> "Hosting is paused on that Mac."
            Peer.RejectReason.REJECT_REASON_PERMISSIONS_MISSING -> "That Mac needs Screen Recording and Accessibility permission."
            Peer.RejectReason.REJECT_REASON_BUSY -> r.message.ifEmpty { "That Mac is busy." }
            else -> r.message.ifEmpty { "The Mac refused the connection." }
        }
    }
}
