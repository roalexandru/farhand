package ai.pmnotes.farhand.android.rtc

import ai.pmnotes.farhand.core.Channel
import ai.pmnotes.farhand.core.ChannelLimits
import ai.pmnotes.farhand.core.IceCandidatePolicy
import ai.pmnotes.farhand.core.IceConfig
import ai.pmnotes.farhand.core.LinkState
import ai.pmnotes.farhand.core.PeerLink
import ai.pmnotes.farhand.core.PeerLinkEvents
import ai.pmnotes.farhand.core.PeerLinkFactory
import android.content.Context
import farhand.v1.Peer
import kotlinx.coroutines.suspendCancellableCoroutine
import org.webrtc.DataChannel
import org.webrtc.DefaultVideoDecoderFactory
import org.webrtc.DefaultVideoEncoderFactory
import org.webrtc.EglBase
import org.webrtc.IceCandidate
import org.webrtc.MediaConstraints
import org.webrtc.MediaStreamTrack
import org.webrtc.PeerConnection
import org.webrtc.PeerConnectionFactory
import org.webrtc.RtpReceiver
import org.webrtc.RtpTransceiver
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.VideoTrack
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** Process-wide libwebrtc state: one factory and one EGL context shared by every session. */
object WebRtc {
    @Volatile private var factory: PeerConnectionFactory? = null
    val eglBase: EglBase by lazy { EglBase.create() }

    @Synchronized
    fun factory(context: Context): PeerConnectionFactory {
        factory?.let { return it }
        PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions.builder(context.applicationContext).createInitializationOptions())
        val f = PeerConnectionFactory.builder()
            .setVideoEncoderFactory(DefaultVideoEncoderFactory(eglBase.eglBaseContext, true, true))
            .setVideoDecoderFactory(DefaultVideoDecoderFactory(eglBase.eglBaseContext))
            .createPeerConnectionFactory()
        factory = f
        return f
    }
}

/**
 * The WebRTC side of a session (protocol README §5): a recvonly video transceiver preferring H.264, and the
 * three data channels `fh-u`, `fh-r` and `fh-f`, all created by the client. Any channel the host opens is closed.
 */
class WebRtcPeerLink(
    context: Context,
    ice: IceConfig,
    private val events: PeerLinkEvents,
    private val onTrack: (VideoTrack) -> Unit,
    private val useHevc: Boolean = false,
) : PeerLink {
    private val factory = WebRtc.factory(context)
    private var pc: PeerConnection? = null
    private var unreliable: DataChannel? = null
    private var reliable: DataChannel? = null
    private var files: DataChannel? = null
    @Volatile private var channelsOpened = false
    @Volatile override var remoteSdp: String? = null
        private set
    @Volatile private var state = PeerConnection.PeerConnectionState.NEW

    override val isConnected: Boolean get() = state == PeerConnection.PeerConnectionState.CONNECTED


    /**
     * H.264 first; H.265 ahead of it only with "Use HEVC video" on, and otherwise left out, so the Mac's answer
     * can't pick it (the Mac answers HEVC whenever the offer lists it).
     */
    private fun preferCodecs(t: RtpTransceiver) {
        try {
            val caps = factory.getRtpReceiverCapabilities(MediaStreamTrack.MediaType.MEDIA_TYPE_VIDEO).codecs
            val hevc = caps.filter { it.name.equals("H265", true) }
            val h264 = caps.filter { it.name.equals("H264", true) }
            val rest = caps.filterNot { it.name.equals("H264", true) || it.name.equals("H265", true) }
            val ordered = (if (useHevc) hevc else emptyList()) + h264 + rest
            if (ordered.isNotEmpty()) t.setCodecPreferences(ordered)
        } catch (_: Throwable) { /* the default order still works; the Mac answers with what both ends have */ }
    }

    private val observer = object : PeerConnection.Observer {
        override fun onIceCandidate(c: IceCandidate) {
            events.onLocalCandidate(Peer.IceCandidate.newBuilder().setCandidate(c.sdp).setSdpMid(c.sdpMid ?: "").setSdpMlineIndex(c.sdpMLineIndex).build())
        }
        override fun onConnectionChange(s: PeerConnection.PeerConnectionState) {
            state = s
            events.onLinkState(when (s) {
                PeerConnection.PeerConnectionState.NEW -> LinkState.NEW
                PeerConnection.PeerConnectionState.CONNECTING -> LinkState.CONNECTING
                PeerConnection.PeerConnectionState.CONNECTED -> LinkState.CONNECTED
                PeerConnection.PeerConnectionState.DISCONNECTED -> LinkState.DISCONNECTED
                PeerConnection.PeerConnectionState.FAILED -> LinkState.FAILED
                PeerConnection.PeerConnectionState.CLOSED -> LinkState.CLOSED
            })
        }
        override fun onTrack(t: RtpTransceiver) { (t.receiver.track() as? VideoTrack)?.let(onTrack) }
        // A client closes any channel the host opens and never reads it.
        override fun onDataChannel(dc: DataChannel) { dc.close() }
        override fun onSignalingChange(s: PeerConnection.SignalingState) {}
        override fun onIceConnectionChange(s: PeerConnection.IceConnectionState) {}
        override fun onIceConnectionReceivingChange(b: Boolean) {}
        override fun onIceGatheringChange(s: PeerConnection.IceGatheringState) {}
        override fun onIceCandidatesRemoved(c: Array<out IceCandidate>) {}
        override fun onAddStream(s: org.webrtc.MediaStream) {}
        override fun onRemoveStream(s: org.webrtc.MediaStream) {}
        override fun onRenegotiationNeeded() {}
        override fun onAddTrack(r: RtpReceiver, s: Array<out org.webrtc.MediaStream>) {}
    }

    private fun channelObserver(reliable: Boolean, isFiles: Boolean = false) = object : DataChannel.Observer {
        override fun onBufferedAmountChange(previous: Long) {}
        override fun onStateChange() {
            val ch = if (isFiles) files else if (reliable) this@WebRtcPeerLink.reliable else unreliable
            if (ch?.state() == DataChannel.State.OPEN && reliable && !channelsOpened) { channelsOpened = true; events.onChannelsOpen() }
            if (ch?.state() == DataChannel.State.CLOSED && reliable) events.onReliableChannelClosed()
        }
        override fun onMessage(buffer: DataChannel.Buffer) {
            if (!buffer.binary) return
            val msg = Channel.decode(copy(buffer.data)) ?: return
            // File messages travel only on fh-f, and nothing else travels there (README §6 Files).
            val isFileKind = msg.hasFileOffer() || msg.hasFileChunk() || msg.hasFileEnd() || msg.hasFileCancel() || msg.hasFileRequest()
            if (isFileKind != isFiles) return
            events.onChannelMessage(msg)
        }
    }

    init {
        val servers = ice.servers.map {
            PeerConnection.IceServer.builder(it.urls).apply { it.username?.let(::setUsername); it.credential?.let(::setPassword) }.createIceServer()
        }
        val cfg = PeerConnection.RTCConfiguration(servers).apply {
            sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
            continualGatheringPolicy = PeerConnection.ContinualGatheringPolicy.GATHER_CONTINUALLY
            iceTransportsType = if (ice.forceRelay) PeerConnection.IceTransportsType.RELAY else PeerConnection.IceTransportsType.ALL
            bundlePolicy = PeerConnection.BundlePolicy.MAXBUNDLE
        }
        pc = factory.createPeerConnection(cfg, observer) ?: error("Couldn't create the peer connection")
        val p = pc!!
        val t = p.addTransceiver(MediaStreamTrack.MediaType.MEDIA_TYPE_VIDEO,
            RtpTransceiver.RtpTransceiverInit(RtpTransceiver.RtpTransceiverDirection.RECV_ONLY))
        preferCodecs(t)
        unreliable = p.createDataChannel("fh-u", DataChannel.Init().apply { ordered = false; maxRetransmits = 0 })
        reliable = p.createDataChannel("fh-r", DataChannel.Init().apply { ordered = true })
        files = p.createDataChannel("fh-f", DataChannel.Init().apply { ordered = true })
        reliable!!.registerObserver(channelObserver(reliable = true))
        unreliable!!.registerObserver(channelObserver(reliable = false))
        files!!.registerObserver(channelObserver(reliable = false, isFiles = true))
    }

    private fun copy(b: ByteBuffer): ByteArray = ByteArray(b.remaining()).also { b.get(it) }

    private suspend fun SdpAwait(block: (SdpObserver) -> Unit): SessionDescription? = suspendCancellableCoroutine { cont ->
        block(object : SdpObserver {
            private var created: SessionDescription? = null
            override fun onCreateSuccess(d: SessionDescription) { created = d; cont.resume(d) }
            override fun onSetSuccess() { if (created == null && cont.isActive) cont.resume(null) }
            override fun onCreateFailure(e: String?) { if (cont.isActive) cont.resumeWithException(IllegalStateException(e ?: "create failed")) }
            override fun onSetFailure(e: String?) { if (cont.isActive) cont.resumeWithException(IllegalStateException(e ?: "set failed")) }
        })
    }

    override suspend fun makeOffer(iceRestart: Boolean): String {
        val p = pc ?: error("closed")
        val c = MediaConstraints().apply {
            mandatory.add(MediaConstraints.KeyValuePair("OfferToReceiveVideo", "true"))
            if (iceRestart) mandatory.add(MediaConstraints.KeyValuePair("IceRestart", "true"))
        }
        val offer = SdpAwait { p.createOffer(it, c) }!!
        SdpAwait { p.setLocalDescription(it, offer) }
        return offer.description
    }

    override suspend fun applyAnswer(sdp: String) {
        val p = pc ?: error("closed")
        // The signed SDP carries the Mac's DTLS fingerprint: candidates inside it are checked like trickled ones.
        val clean = sdp.lineSequence().filter { !it.startsWith("a=candidate:") || IceCandidatePolicy.isAcceptableRemote(it) }.joinToString("\r\n").let {
            if (it.endsWith("\r\n")) it else it + "\r\n"
        }
        SdpAwait { p.setRemoteDescription(it, SessionDescription(SessionDescription.Type.ANSWER, clean)) }
        remoteSdp = sdp
    }

    override fun addRemoteCandidate(c: Peer.IceCandidate) {
        if (c.candidate.isEmpty() || !IceCandidatePolicy.isAcceptableRemote(c.candidate)) return
        pc?.addIceCandidate(IceCandidate(c.sdpMid, c.sdpMlineIndex, c.candidate))
    }

    override fun send(bytes: ByteArray, reliable: Boolean): Boolean {
        if (bytes.size > ChannelLimits.MAX_MESSAGE_BYTES) return false
        val ch = (if (reliable) this.reliable else unreliable) ?: return false
        if (ch.state() != DataChannel.State.OPEN) return false
        return ch.send(DataChannel.Buffer(ByteBuffer.wrap(bytes), true))
    }

    override fun sendFile(bytes: ByteArray): Boolean {
        val ch = files ?: return false
        if (ch.state() != DataChannel.State.OPEN || bytes.size > ChannelLimits.MAX_MESSAGE_BYTES) return false
        return ch.send(DataChannel.Buffer(ByteBuffer.wrap(bytes), true))
    }

    override val filesBufferedAmount: Long get() = files?.bufferedAmount() ?: 0

    private val lastFrames = AtomicLong(0)

    override suspend fun framesDecoded(): Long = suspendCancellableCoroutine { cont ->
        val p = pc ?: return@suspendCancellableCoroutine cont.resume(lastFrames.get())
        p.getStats { report ->
            val n = report.statsMap.values.filter { it.type == "inbound-rtp" && it.members["kind"] == "video" }
                .sumOf { (it.members["framesDecoded"] as? Number)?.toLong() ?: 0L }
            lastFrames.set(n)
            if (cont.isActive) cont.resume(n)
        }
    }

    /** One look at the connection, for telemetry and the route badge (W3C stats). */
    fun stats(cb: (LinkStats) -> Unit) {
        val p = pc ?: return
        p.getStats { report ->
            val m = report.statsMap
            fun num(o: org.webrtc.RTCStats?, k: String) = (o?.members?.get(k) as? Number)?.toDouble()
            val inbound = m.values.firstOrNull { it.type == "inbound-rtp" && it.members["kind"] == "video" }
            val transport = m.values.firstOrNull { it.type == "transport" }
            val pairId = transport?.members?.get("selectedCandidatePairId") as? String
            val pair = pairId?.let { m[it] } ?: m.values.firstOrNull { it.type == "candidate-pair" && it.members["nominated"] == true && it.members["state"] == "succeeded" }
            val local = (pair?.members?.get("localCandidateId") as? String)?.let { m[it] }
            val remote = (pair?.members?.get("remoteCandidateId") as? String)?.let { m[it] }
            val codec = (inbound?.members?.get("codecId") as? String)?.let { m[it] }?.members?.get("mimeType") as? String
            val frames = num(inbound, "framesDecoded") ?: 0.0
            val decodeTime = num(inbound, "totalDecodeTime")
            val lt = local?.members?.get("candidateType") as? String ?: "unknown"
            val rt = remote?.members?.get("candidateType") as? String ?: "unknown"
            val remoteAddr = (remote?.members?.get("address") ?: remote?.members?.get("ip")) as? String ?: ""
            cb(LinkStats(
                rttMs = num(pair, "currentRoundTripTime")?.times(1000),
                fps = num(inbound, "framesPerSecond"),
                decodeMs = if (decodeTime != null && frames > 0) decodeTime * 1000 / frames else null,
                jitterMs = num(inbound, "jitter")?.times(1000),
                bytesIn = num(pair, "bytesReceived")?.toLong() ?: 0,
                bytesOut = num(pair, "bytesSent")?.toLong() ?: 0,
                lost = num(inbound, "packetsLost")?.toLong() ?: 0,
                received = num(inbound, "packetsReceived")?.toLong() ?: 0,
                freezes = num(inbound, "freezeCount")?.toLong() ?: 0,
                freezeS = num(inbound, "totalFreezesDuration") ?: 0.0,
                pli = num(inbound, "pliCount")?.toLong() ?: 0,
                width = num(inbound, "frameWidth")?.toInt() ?: 0,
                height = num(inbound, "frameHeight")?.toInt() ?: 0,
                codec = when (codec?.substringAfter('/')?.lowercase()) { "h264" -> "h264"; "h265" -> "hevc"; "vp8" -> "vp8"; "vp9" -> "vp9"; "av1" -> "av1"; null -> "unknown"; else -> "unknown" },
                localType = lt.takeIf { it in setOf("host", "srflx", "prflx", "relay") } ?: "unknown",
                remoteType = rt.takeIf { it in setOf("host", "srflx", "prflx", "relay") } ?: "unknown",
                route = when {
                    lt == "relay" || rt == "relay" -> "relay"
                    lt == "host" && rt == "host" -> if (remoteAddr.contains(':')) "ipv6" else "lan"
                    pair == null -> "unknown"
                    else -> "internet"
                },
            ))
        }
    }

    override fun close() {
        listOf(unreliable, reliable, files).forEach { runCatching { it?.unregisterObserver(); it?.close(); it?.dispose() } }
        runCatching { pc?.close(); pc?.dispose() }
        pc = null
    }
}

data class LinkStats(
    val rttMs: Double?, val fps: Double?, val decodeMs: Double?, val jitterMs: Double?,
    val bytesIn: Long, val bytesOut: Long, val lost: Long, val received: Long,
    val freezes: Long, val freezeS: Double, val pli: Long, val width: Int, val height: Int,
    val codec: String, val localType: String, val remoteType: String, val route: String,
)

class WebRtcPeerLinkFactory(
    private val context: Context,
    private val useHevc: Boolean = false,
    private val onTrack: (VideoTrack) -> Unit,
) : PeerLinkFactory {
    @Volatile var current: WebRtcPeerLink? = null
    override fun create(ice: IceConfig, events: PeerLinkEvents): PeerLink =
        WebRtcPeerLink(context, ice, events, onTrack, useHevc).also { current = it }
}
