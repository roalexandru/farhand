package ai.pmnotes.farhand.core

import com.google.protobuf.ByteString
import farhand.v1.Datachannel as D
import farhand.v1.Pairing
import farhand.v1.Peer
import farhand.v1.Signaling
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.delay
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** A pretend Mac: verifies what the client signs and answers like a host would. */
private class FakeRoom(val host: DeviceIdentity, val clientId: String, val clientKey: ByteArray) : SignalingTransport {
    override var state: SignalingState = SignalingState.Idle
    override var listener: SignalingListener? = null
    val verifier = PeerMessageVerifier(host.deviceId)
    val seen = ArrayList<Peer.PeerMessageBody>()
    var answerWithFingerprint = "a=fingerprint:sha-256 AA"
    var lastSession = ""

    override fun start() {
        state = SignalingState.Connected(Signaling.Role.ROLE_CLIENT)
        listener?.onState(state)
        listener?.onFrame(Signaling.SignalingFrame.newBuilder().setWelcome(
            Signaling.Welcome.newBuilder().setRole(Signaling.Role.ROLE_CLIENT).setHostOnline(true)).build())
    }
    var stopped = false
    override fun stop() { stopped = true }
    override fun reconnectNow() {}
    override fun sendPairing(toDeviceId: String, message: Pairing.PairingMessage) {}

    override fun relay(toDeviceId: String, payload: ByteArray) {
        val r = verifier.verify(payload) { if (it == clientId) clientKey else null }
        val body = (r as? PeerResult.Ok)?.body ?: error("host rejected the client's message: $r")
        seen += body
        lastSession = body.sessionId
        if (body.kindCase == Peer.PeerMessageBody.KindCase.OFFER) {
            val ans = PeerMessages.newBody(host.deviceId, clientId, body.sessionId)
                .setAnswer(Peer.SessionAnswer.newBuilder().setSdp("v=0\n$answerWithFingerprint\n")
                    .setDisplay(Peer.DisplayInfo.newBuilder().setWidthPx(2560).setHeightPx(1440))).build()
            listener?.onFrame(Signaling.SignalingFrame.newBuilder().setRelay(Signaling.Relay.newBuilder()
                .setFromDeviceId(host.deviceId).setToDeviceId(clientId)
                .setPayload(ByteString.copyFrom(PeerMessages.sign(ans, host)))).build())
        }
    }
}

private class FakeLink(val events: PeerLinkEvents) : PeerLink {
    override var remoteSdp: String? = null
    override var isConnected = false
    var offers = 0
    var closed = false
    override suspend fun makeOffer(iceRestart: Boolean): String { offers++; return "v=0\na=fingerprint:sha-256 AA\n" }
    override suspend fun applyAnswer(sdp: String) { remoteSdp = sdp }
    override fun addRemoteCandidate(c: Peer.IceCandidate) {}
    override fun send(bytes: ByteArray, reliable: Boolean) = true
    override fun sendFile(bytes: ByteArray) = true
    override val filesBufferedAmount = 0L
    override suspend fun framesDecoded() = 0L
    override fun close() { closed = true }
}

class ClientSessionTest {
    private fun ids(): Pair<DeviceIdentity, DeviceIdentity> =
        DeviceIdentity(StoredKeys(Rand.bytes(32), Rand.bytes(32))) to DeviceIdentity(StoredKeys(Rand.bytes(32), Rand.bytes(32)))

    private suspend fun waitFor(what: String, cond: () -> Boolean) {
        repeat(200) { if (cond()) return; delay(10) }
        error("timed out waiting for $what")
    }

    @Test fun offerIsSignedAnswerIsVerifiedAndSessionGoesLive() = runBlocking(Dispatchers.Default) {
        val (me, mac) = ids()
        val room = FakeRoom(mac, me.deviceId, me.ed25519Public)
        var link: FakeLink? = null
        val phases = ArrayList<ClientPhase>()
        val host = TrustedHost(mac.deviceId, mac.ed25519Public, mac.x25519Public, "Studio Mac")
        val s = ClientSession(host, me, room, { IceConfig(emptyList(), false) },
            { _, ev -> FakeLink(ev).also { link = it } },
            object : ClientSessionListener { override fun onPhase(phase: ClientPhase) { phases += phase }; override fun onMessage(m: D.ChannelMessage) {} })
        s.connect()
        waitFor("answer") { link?.remoteSdp != null }
        assertEquals(Peer.PeerMessageBody.KindCase.OFFER, room.seen.first().kindCase)
        assertTrue(SessionId.isValid(room.lastSession))
        assertEquals(2560, s.display?.widthPx)
        link!!.events.onLinkState(LinkState.CONNECTED)
        waitFor("live") { s.phase == ClientPhase.Live }
        s.destroy()
    }

    @Test fun destroyRightAfterEndStillSendsTheEndAndClosesEverything() = runBlocking(Dispatchers.Default) {
        val (me, mac) = ids()
        val room = FakeRoom(mac, me.deviceId, me.ed25519Public)
        var link: FakeLink? = null
        val host = TrustedHost(mac.deviceId, mac.ed25519Public, mac.x25519Public, "Mac")
        val s = ClientSession(host, me, room, { IceConfig(emptyList(), false) }, { _, ev -> FakeLink(ev).also { link = it } },
            object : ClientSessionListener { override fun onPhase(phase: ClientPhase) {}; override fun onMessage(m: D.ChannelMessage) {} })
        s.connect()
        waitFor("answer") { link?.remoteSdp != null }
        link!!.events.onLinkState(LinkState.CONNECTED)
        waitFor("live") { s.phase == ClientPhase.Live }
        // What the screen does: End, then the view model is cleared and destroys the session at once.
        s.end(); s.destroy()
        waitFor("signed end") { room.seen.any { it.kindCase == Peer.PeerMessageBody.KindCase.END } }
        waitFor("link closed") { link!!.closed }
        waitFor("signaling stopped") { room.stopped }
    }

    @Test fun messageForAnotherSessionIsIgnored() = runBlocking(Dispatchers.Default) {
        val (me, mac) = ids()
        val room = FakeRoom(mac, me.deviceId, me.ed25519Public)
        var link: FakeLink? = null
        val host = TrustedHost(mac.deviceId, mac.ed25519Public, mac.x25519Public, "Mac")
        val s = ClientSession(host, me, room, { IceConfig(emptyList(), false) }, { _, ev -> FakeLink(ev).also { link = it } },
            object : ClientSessionListener { override fun onPhase(phase: ClientPhase) {}; override fun onMessage(m: D.ChannelMessage) {} })
        s.connect()
        waitFor("answer") { link?.remoteSdp != null }
        val end = PeerMessages.newBody(mac.deviceId, me.deviceId, "0".repeat(32))
            .setEnd(Peer.SessionEnd.newBuilder().setReason(Peer.EndReason.END_REASON_USER)).build()
        room.listener!!.onFrame(Signaling.SignalingFrame.newBuilder().setRelay(Signaling.Relay.newBuilder()
            .setFromDeviceId(mac.deviceId).setToDeviceId(me.deviceId).setPayload(ByteString.copyFrom(PeerMessages.sign(end, mac)))).build())
        delay(150)
        assertTrue(s.phase !is ClientPhase.Ended)
        s.destroy()
    }

    @Test fun hostRestartIsDetectedFromTheFingerprint() {
        assertTrue(ClientSession.hostRestarted("a=fingerprint:sha-256 AA", "x\na=fingerprint:sha-256 BB"))
        assertTrue(!ClientSession.hostRestarted("a=fingerprint:sha-256 AA", "x\na=fingerprint:sha-256 aa"))
        assertTrue(!ClientSession.hostRestarted(null, "a=fingerprint:sha-256 BB"))
    }

    @Test fun pasteSplitsLinesAndKeepsSurrogatePairs() {
        val m = Channel.paste("ab\ncd")!!
        assertEquals(listOf("TEXT", "KEY", "KEY", "TEXT"), m.map { if (it.hasText()) "TEXT" else "KEY" })
        val emoji = "😀".repeat(3000)
        Channel.paste(emoji)!!.forEach { assertTrue(it.text.text.length <= 4096 && !Character.isHighSurrogate(it.text.text.last())) }
    }
}

class TerminalBufferTest {
    private fun feed(t: ai.pmnotes.farhand.core.terminal.TerminalBuffer, s: String) = t.feed(s.toByteArray())

    @Test fun printsWrapsAndScrolls() {
        val t = ai.pmnotes.farhand.core.terminal.TerminalBuffer(5, 3)
        feed(t, "hello world\r\nab")
        assertEquals(listOf(" worl", "d", "ab"), t.screenText())
        assertTrue(t.text().contains("hello"))
        assertEquals(1, t.scrollbackSize())
    }

    @Test fun cursorMovesEraseAndColors() {
        val t = ai.pmnotes.farhand.core.terminal.TerminalBuffer(10, 3)
        feed(t, "\u001B[2;3Hx\u001B[1;31mR\u001B[0m\u001B[1;1H\u001B[K")
        assertEquals("", t.screenText()[0])
        assertEquals("  xR", t.screenText()[1])
        assertEquals(ai.pmnotes.farhand.core.terminal.TerminalBuffer.palette(1), t.line(t.scrollbackSize() + 1)[3].fg)
    }

    @Test fun utf8AndAltScreenAndReplies() {
        val t = ai.pmnotes.farhand.core.terminal.TerminalBuffer(10, 3)
        var got = ""
        t.reply = { got += String(it) }
        feed(t, "é😀\u001B[?1049hALT\u001B[?1049l\u001B[6n")
        assertEquals("é😀", t.screenText()[0])
        assertEquals("\u001B[1;3R", got)
    }

    @Test fun leavingAltScreenAfterTheScreenGrewKeepsTheBufferDrawable() {
        val t = ai.pmnotes.farhand.core.terminal.TerminalBuffer(10, 3)
        feed(t, "a\r\nb\r\nc\u001B[3;3H\u001B[?1049h")
        t.resize(20, 10)
        feed(t, "\u001B[?1049l")
        for (y in 0 until t.scrollbackSize() + 10) t.line(y)
        feed(t, "\u001B[10;20Hz")
        assertEquals("a", t.screenText()[0])
    }

    @Test fun invalidUtf8NeverThrows() {
        val t = ai.pmnotes.farhand.core.terminal.TerminalBuffer(10, 3)
        t.feed(byteArrayOf(0xF7.toByte(), 0xBF.toByte(), 0xBF.toByte(), 0xBF.toByte(), 0xED.toByte(), 0xA0.toByte(), 0x80.toByte(), 'x'.code.toByte()))
        t.text()
        assertTrue(t.screenText()[0].endsWith("x"))
    }
}

class TouchAndIceTest {
    private fun interp(mode: TouchMode = TouchMode.TRACKPAD): Pair<TouchInterpreter, MutableList<TouchAction>> {
        val out = ArrayList<TouchAction>()
        return TouchInterpreter({ out += it }, mode).also { it.first(); it.setGeometry(1000f, 500f) } to out
    }
    private fun TouchInterpreter.first() {}

    @Test fun tapClicksAtTheCursor() {
        val (t, out) = interp()
        t.down(1, 100f, 100f, 0); t.up(1, 80)
        assertEquals(TouchAction.Click(0.5f, 0.5f, 0, 1), out.single())
    }

    @Test fun trackpadMovesRelativelyAndDirectJumps() {
        val (t, out) = interp()
        t.down(1, 100f, 100f, 0); t.move(1, 200f, 100f, 20); t.up(1, 40)
        assertTrue(out.first() is TouchAction.Move && (out.first() as TouchAction.Move).x > 0.5f)
        val (d, out2) = interp(TouchMode.DIRECT)
        d.down(1, 250f, 250f, 0)
        assertEquals(TouchAction.Move(0.25f, 0.5f), out2.first())
    }

    @Test fun tapThenPressAndMoveDrags() {
        val (t, out) = interp()
        t.down(1, 100f, 100f, 0); t.up(1, 50)
        t.down(1, 100f, 100f, 150); t.move(1, 160f, 100f, 200); t.up(1, 300)
        assertTrue(out.any { it is TouchAction.ButtonDown } && out.any { it is TouchAction.ButtonUp })
    }

    @Test fun twoFingerDragScrollsAndTapRightClicks() {
        val (t, out) = interp()
        t.down(1, 100f, 100f, 0); t.down(2, 200f, 100f, 0)
        t.move(1, 100f, 160f, 30); t.move(2, 200f, 160f, 30)
        t.up(1, 60); t.up(2, 60)
        assertTrue(out.any { it is TouchAction.Scroll && it.dy > 0 })
        val (u, out2) = interp()
        u.down(1, 100f, 100f, 0); u.down(2, 200f, 100f, 0); u.up(1, 80); u.up(2, 80)
        assertEquals(TouchAction.Click(0.5f, 0.5f, 1, 1), out2.single())
    }

    @Test fun longPressRightClicks() {
        val (t, out) = interp()
        t.down(1, 100f, 100f, 0); t.tick(600); t.up(1, 700)
        assertEquals(TouchAction.Click(0.5f, 0.5f, 1, 1), out.single())
    }

    @Test fun peerCandidatesAreFiltered() {
        fun c(addr: String, port: Int = 5000) = "candidate:1 1 udp 2122260223 $addr $port typ host generation 0"
        assertTrue(IceCandidatePolicy.isAcceptableRemote(c("192.168.1.20")))
        assertTrue(IceCandidatePolicy.isAcceptableRemote(c("2001:db8::1")))
        assertTrue(IceCandidatePolicy.isAcceptableRemote(c("3f2a1b4c-1111-4444-8888-aaaaaaaaaaaa.local")))
        listOf(c("127.0.0.1"), c("0.0.0.0"), c("::1"), c("224.0.0.1"), c("255.255.255.255"), c("10.0.0.1", 0), c("evil.example.com")).forEach {
            assertTrue(!IceCandidatePolicy.isAcceptableRemote(it), it)
        }
    }
}

class FileTransferTest {
    private class MemStore : IncomingStore {
        val saved = HashMap<String, ByteArray>()
        override fun freeSpace(): Long? = null
        override fun create(name: String, mimeType: String) = object : IncomingFile {
            val buf = java.io.ByteArrayOutputStream()
            override val output = buf
            override fun commit(): String { saved[name] = buf.toByteArray(); return "Downloads/$name" }
            override fun discard() {}
        }
    }

    @Test fun sendsAndReceivesWithHashCheck() {
        val data = Rand.bytes(200_000)
        lateinit var receiver: FileTransfer
        lateinit var sender: FileTransfer
        val got = ArrayList<FileEvent>()
        val sent = ArrayList<FileEvent>()
        // The "host" side receives with even/odd swapped: simulate by having the receiver see the sender's odd ids.
        val store = MemStore()
        receiver = FileTransfer({ m -> senderView(sender, m); true }, { 0 }, { _, f -> f() }, { got += it })
        receiver.incomingStore = store
        sender = FileTransfer({ m -> receiverHostView(receiver, m); true }, { 0 }, { _, f -> f() }, { sent += it })
        sender.send(listOf(BytesSource("../../evil.txt", data, "text/plain")))
        assertTrue(got.any { it is FileEvent.Received }, "got=$got sent=$sent")
        assertTrue(store.saved["evil.txt"]!!.contentEquals(data))
        assertTrue(sent.any { it is FileEvent.Sent })
    }

    private fun senderView(s: FileTransfer, m: farhand.v1.Datachannel.ChannelMessage) {
        val b = m.toBuilder()
        if (m.hasFileEnd()) b.setFileEnd(m.fileEnd.toBuilder().setId(m.fileEnd.id - 1))
        if (m.hasFileCancel()) b.setFileCancel(m.fileCancel.toBuilder().setId(m.fileCancel.id - 1))
        s.handle(b.build())
    }

    /** Rewrites odd (client) ids to even (host) ids so one class can stand in for both ends. */
    private fun receiverHostView(r: FileTransfer, m: farhand.v1.Datachannel.ChannelMessage) {
        val b = m.toBuilder()
        when {
            m.hasFileOffer() -> b.setFileOffer(m.fileOffer.toBuilder().setId(m.fileOffer.id + 1))
            m.hasFileChunk() -> b.setFileChunk(m.fileChunk.toBuilder().setId(m.fileChunk.id + 1))
            m.hasFileEnd() -> b.setFileEnd(m.fileEnd.toBuilder().setId(m.fileEnd.id + 1))
        }
        r.handle(b.build())
    }

    @Test fun gateRefusesUnrequestedFiles() {
        var t = 1_000L
        val g = HostFileGate { t }
        val offer = farhand.v1.Datachannel.FileOffer.newBuilder().setId(2).setCount(2).setIndex(0).build()
        assertTrue(g.refusal(offer, clipboardShared = true) != null)
        g.requested(); t += 2_000
        assertEquals(null, g.refusal(offer, true))
        t += 5_000
        assertEquals(null, g.refusal(offer.toBuilder().setId(4).setIndex(1).build(), true))
        assertTrue(g.refusal(offer.toBuilder().setId(6).setIndex(0).build(), true) != null)
        assertEquals("evil.txt", FileName.sanitize("../../.evil.txt"))
    }
}
