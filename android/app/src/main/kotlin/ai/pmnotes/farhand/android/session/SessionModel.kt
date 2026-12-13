package ai.pmnotes.farhand.android.session

import ai.pmnotes.farhand.android.farhand
import ai.pmnotes.farhand.android.rtc.WebRtcPeerLinkFactory
import ai.pmnotes.farhand.core.Channel
import ai.pmnotes.farhand.core.ClientPhase
import ai.pmnotes.farhand.core.ClientSession
import ai.pmnotes.farhand.core.ClientSessionListener
import ai.pmnotes.farhand.core.FileEvent
import ai.pmnotes.farhand.android.data.DownloadsStore
import ai.pmnotes.farhand.android.data.UriSource
import android.net.Uri
import androidx.core.content.FileProvider
import java.io.File
import ai.pmnotes.farhand.core.HID
import ai.pmnotes.farhand.core.SignalingClient
import ai.pmnotes.farhand.core.TouchAction
import ai.pmnotes.farhand.core.TrustedHost
import ai.pmnotes.farhand.core.terminal.TerminalBuffer
import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.PersistableBundle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import farhand.v1.Datachannel as D
import farhand.v1.Peer
import org.webrtc.VideoTrack

/** One connection to one Mac, for the session or the terminal screen. Survives rotation (it's a ViewModel). */
class SessionModel(app: Application) : AndroidViewModel(app) {
    private val fh = app.farhand
    var host: TrustedHost? = null; private set
    var terminalOnly = false; private set
    private var session: ClientSession? = null
    private var linkFactory: WebRtcPeerLinkFactory? = null

    var phase by mutableStateOf<ClientPhase>(ClientPhase.Idle); private set
    var videoTrack by mutableStateOf<VideoTrack?>(null); private set
    var display by mutableStateOf<Peer.DisplayInfo?>(null); private set
    var displayList by mutableStateOf<D.DisplayList?>(null); private set
    var features by mutableStateOf<D.HostFeatures>(D.HostFeatures.getDefaultInstance()); private set
    var hostStatus by mutableStateOf<D.HostStatus>(D.HostStatus.getDefaultInstance()); private set
    var cursor by mutableStateOf<D.CursorPosition?>(null); private set
    var quality by mutableStateOf(Peer.QualityPreset.QUALITY_PRESET_AUTO); private set
    var privacy by mutableStateOf(D.PrivacyScreen.PRIVACY_SCREEN_OFF); private set
    var notice by mutableStateOf<String?>(null)
    /** Terminal: the screen buffer and a counter that changes when it does. */
    val terminal = TerminalBuffer(80, 24)
    var terminalVersion by mutableLongStateOf(0L); private set
    var terminalExited by mutableStateOf<String?>(null); private set
    /** The file being sent or received, for the progress chip. */
    var transfer by mutableStateOf<FileEvent.Progress?>(null); private set

    private var modifiers = 0
    private val network = object : ConnectivityManager.NetworkCallback() {
        private var first = true
        override fun onAvailable(n: Network) { if (first) first = false else session?.networkChanged() }
    }

    val endMessage: String get() = session?.endMessage.orEmpty()

    fun start(hostId: String, terminalOnly: Boolean) {
        if (session != null && host?.deviceId == hostId && this.terminalOnly == terminalOnly) return
        stop()
        val h = fh.trust.host(hostId) ?: run { phase = ClientPhase.Failed("This Mac is no longer paired."); return }
        host = h
        this.terminalOnly = terminalOnly
        fh.settings.touchLastUsed(hostId)
        val api = fh.api(h.apiBase)
        quality = Peer.QualityPreset.forNumber(fh.settings.macQuality(hostId)) ?: Peer.QualityPreset.QUALITY_PRESET_AUTO
        val options = Peer.SessionOptions.newBuilder()
            .setTerminalOnly(terminalOnly)
            .setSwapCtrlCmd(false)
            .setForceRelay(fh.settings.alwaysRelay)
            .setClipboardSync(fh.settings.shareClipboard && !terminalOnly)
            .setQuality(Peer.VideoQuality.newBuilder().setPreset(quality))
            .setAfterSession(Peer.AfterSession.forNumber(fh.settings.macAfterSession(hostId)) ?: Peer.AfterSession.AFTER_SESSION_RESTORE)
            .setClientName(fh.settings.chosenDeviceName())
            .build()
        val factory = WebRtcPeerLinkFactory(getApplication()) { t -> videoTrack = t }
        linkFactory = factory
        terminal.reply = { bytes -> Channel.terminalInputs(bytes).forEach { session?.send(it) } }
        val s = ClientSession(h, fh.identity, SignalingClient(api, h.deviceId), { api.iceConfig() }, factory, listener, options)
        s.incomingStore = DownloadsStore(getApplication())
        session = s
        s.connect()
        (getApplication<Application>().getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
            .runCatching { registerDefaultNetworkCallback(network) }
    }

    private val listener = object : ClientSessionListener {
        override fun onFileEvent(e: FileEvent) { android.os.Handler(android.os.Looper.getMainLooper()).post { onFile(e) } }

        override fun onPhase(phase: ClientPhase) {
            this@SessionModel.phase = phase
            display = session?.display ?: display
        }

        override fun onChannelsOpen() {
            val id = host?.deviceId ?: return
            if (terminalOnly) {
                session?.send(Channel.terminalOpen(terminal.cols, terminal.rows))
            } else {
                // The privacy screen choice is kept per Mac and sent again each session (once the host says it allows it).
            }
            fh.settings.touchLastUsed(id)
        }

        override fun onMessage(m: D.ChannelMessage) {
            when (m.kindCase) {
                D.ChannelMessage.KindCase.DISPLAY -> display = m.display
                D.ChannelMessage.KindCase.DISPLAY_LIST -> displayList = m.displayList
                D.ChannelMessage.KindCase.HOST_STATUS -> { hostStatus = m.hostStatus; privacy = m.hostStatus.privacyScreen }
                D.ChannelMessage.KindCase.HOST_FEATURES -> {
                    val first = !features.privacyScreen && m.hostFeatures.privacyScreen
                    features = m.hostFeatures
                    val saved = host?.let { fh.settings.macPrivacy(it.deviceId) } ?: 0
                    if (first && saved != 0 && !terminalOnly) D.PrivacyScreen.forNumber(saved)?.let { setPrivacy(it, remember = false) }
                }
                D.ChannelMessage.KindCase.CURSOR -> cursor = m.cursor
                D.ChannelMessage.KindCase.CLIPBOARD -> if (fh.settings.shareClipboard) putLocalClipboard(m.clipboard.text)
                D.ChannelMessage.KindCase.TERMINAL_OUTPUT -> {
                    terminal.feed(m.terminalOutput.data.toByteArray())
                    terminalVersion = terminal.version
                }
                D.ChannelMessage.KindCase.TERMINAL_EXIT -> terminalExited =
                    m.terminalExit.reason.ifEmpty { if (m.terminalExit.status == 0) "The shell ended." else "The shell ended (status ${m.terminalExit.status})." }
                else -> {}
            }
        }
    }

    private fun onFile(e: FileEvent) {
        when (e) {
            is FileEvent.Progress -> transfer = if (e.done >= e.size) null else e
            is FileEvent.Received -> { transfer = null; notice = "Saved ${e.name} to ${e.location}." }
            is FileEvent.Sent -> { transfer = null; if (e.index + 1 == e.count) notice = if (e.count == 1) "Sent ${e.name}." else "Sent ${e.count} files." }
            is FileEvent.Failed -> { transfer = null; notice = "${e.name}: ${e.reason}" }
            is FileEvent.Notice -> notice = e.text
            is FileEvent.ReceivedClipboard -> putLocalImage(e.data, e.mimeType)
        }
    }

    private fun putLocalImage(data: ByteArray, mime: String) {
        val app = getApplication<Application>()
        val dir = File(app.cacheDir, "clipboard").apply { mkdirs(); listFiles()?.forEach { it.delete() } }
        val ext = when (mime) { "image/png" -> "png"; "image/jpeg" -> "jpg"; "image/tiff" -> "tiff"; else -> "bin" }
        val f = File(dir, "mac-clipboard.$ext").apply { writeBytes(data) }
        val uri = FileProvider.getUriForFile(app, app.packageName + ".files", f)
        val cm = app.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newUri(app.contentResolver, "Image from Mac", uri))
        notice = "The Mac's image is on the clipboard."
    }

    fun sendFiles(uris: List<Uri>) {
        val app = getApplication<Application>()
        val sources = uris.map { UriSource(app, it) }
        val unknown = sources.filter { it.size < 0 }
        if (unknown.isNotEmpty()) notice = "Couldn't read the size of ${unknown.first().name}."
        val ok = sources.filter { it.size >= 0 }
        if (ok.isNotEmpty()) session?.sendFiles(ok)
    }

    fun getMacClipboard() = session?.requestHostClipboard()
    fun cancelTransfers() = session?.cancelTransfers()

    private fun putLocalClipboard(text: String) {
        val cm = getApplication<Application>().getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = ClipData.newPlainText("Farhand", text)
        // Text from the Mac may be sensitive: keep it out of the clipboard preview (Android 13+).
        if (Build.VERSION.SDK_INT >= 33) clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
        cm.setPrimaryClip(clip)
    }

    // region input

    fun onTouch(a: TouchAction) {
        val s = session ?: return
        when (a) {
            is TouchAction.Move -> s.move(a.x, a.y)
            is TouchAction.Click -> {
                val b = if (a.button == 1) D.MouseButton.MOUSE_BUTTON_RIGHT else D.MouseButton.MOUSE_BUTTON_LEFT
                s.move(a.x, a.y)
                s.send(Channel.button(b, true, a.x, a.y, a.count))
                s.send(Channel.button(b, false, a.x, a.y, a.count))
            }
            is TouchAction.ButtonDown -> s.send(Channel.button(D.MouseButton.MOUSE_BUTTON_LEFT, true, a.x, a.y, a.count))
            is TouchAction.ButtonUp -> s.send(Channel.button(D.MouseButton.MOUSE_BUTTON_LEFT, false, a.x, a.y))
            is TouchAction.Scroll -> s.send(Channel.scroll(a.dx, a.dy, D.ScrollPhase.forNumber(a.phase) ?: D.ScrollPhase.SCROLL_PHASE_NONE))
            is TouchAction.Zoom, is TouchAction.Pan -> {}
        }
    }

    /** A key on the key strip or a hardware keyboard. Modifier keys are sent as their own events (README §6). */
    fun key(usage: Int, down: Boolean, repeat: Boolean = false) {
        val bit = HID.modifierBit(usage)
        if (bit != 0) modifiers = if (down) modifiers or bit else modifiers and bit.inv()
        session?.send(Channel.key(usage, down, modifiers, repeat))
    }

    fun tapKey(usage: Int, withModifiers: List<Int> = emptyList()) {
        withModifiers.forEach { key(it, true) }
        key(usage, true); key(usage, false)
        withModifiers.reversed().forEach { key(it, false) }
    }

    fun type(text: String) {
        if (text.isEmpty()) return
        Channel.paste(text)?.forEach { session?.send(it) }
    }

    /** Puts this device's clipboard on the Mac's clipboard. */
    fun sendClipboard(text: String) {
        val m = Channel.clipboard(text) ?: run { notice = "That text is too long to share."; return }
        session?.send(m)
    }

    fun releaseAll() { modifiers = 0; session?.send(Channel.releaseAll) }

    fun terminalInput(bytes: ByteArray) = Channel.terminalInputs(bytes).forEach { session?.send(it) }

    fun terminalResize(cols: Int, rows: Int) {
        if (cols == terminal.cols && rows == terminal.rows) return
        terminal.resize(cols, rows)
        terminalVersion = terminal.version
        session?.send(Channel.terminalResize(cols, rows))
    }

    // endregion

    // region controls

    fun changeQuality(p: Peer.QualityPreset) {
        quality = p
        host?.let { fh.settings.setMacQuality(it.deviceId, p.number) }
        session?.setQuality(p)
    }

    fun selectDisplay(id: Int) = session?.send(Channel.selectDisplay(id))
    fun setResolution(mode: D.DisplayMode?) = session?.send(Channel.setResolution(mode ?: D.DisplayMode.getDefaultInstance()))

    fun setPrivacy(mode: D.PrivacyScreen, remember: Boolean = true) {
        if (!features.privacyScreen) return
        if (remember) host?.let { fh.settings.setMacPrivacy(it.deviceId, mode.number) }
        session?.send(Channel.privacyScreen(mode))
    }

    /** Types the password into the Mac's lock screen. Only while the Mac says it shows its lock screen. */
    fun unlock(password: String): Boolean {
        val s = session ?: return false
        if (!hostStatus.screenLocked || password.isEmpty()) return false
        if (features.unlock) {
            s.send(Channel.unlock(password) ?: return false)
        } else {
            // A host up to 0.1.10 types wherever the focus is, so this goes only while it reports its lock screen.
            password.take(ai.pmnotes.farhand.core.ChannelLimits.MAX_UNLOCK_UTF16).forEach { s.send(Channel.text(it.toString())) }
            s.send(Channel.key(HID.RETURN, true, 0)); s.send(Channel.key(HID.RETURN, false, 0))
        }
        return true
    }

    fun reconnect() = session?.reconnect()

    fun end() {
        releaseAll()
        session?.end()
    }

    fun stop() {
        session?.let { it.end(); it.destroy() }
        session = null
        videoTrack = null
        runCatching {
            (getApplication<Application>().getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).unregisterNetworkCallback(network)
        }
    }

    override fun onCleared() { stop() }

    // endregion
}
