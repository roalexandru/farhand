package ai.pmnotes.farhand.core

import com.google.protobuf.ByteString
import farhand.v1.Common
import farhand.v1.Pairing
import farhand.v1.Signaling
import java.util.Timer
import java.util.TimerTask

sealed class PairingPhase {
    object Idle : PairingPhase()
    object Connecting : PairingPhase()
    object WaitingForHost : PairingPhase()
    /** The six digits the user types on the Mac. */
    data class ShowCode(val code: String) : PairingPhase()
    data class Paired(val host: TrustedHost) : PairingPhase()
    object Rejected : PairingPhase()
    data class Failed(val message: String) : PairingPhase()
}

/** Client side of QR pairing (protocol README §4). Verifies everything against the key in the invite. */
class ClientPairing(
    private val invite: PairingInvite,
    private val identity: DeviceIdentity,
    private val trust: TrustStore,
    private val api: ApiClient,
    private val deviceName: String,
    private val appVersion: String,
    private val onPhase: (PairingPhase) -> Unit,
    private val transport: SignalingTransport = SignalingClient(api, invite.hostDeviceId, invite.windowToken),
    /** Debug builds only: keep a dev server on this machine (ApiBasePolicy) as the Mac's server. */
    private val allowDevServer: Boolean = false,
) : SignalingListener {
    private val lock = Any()
    private val clientNonce = Rand.bytes(16)
    private var requestSent = false
    private var requestHash = ByteArray(0)
    private var hostNonce: ByteArray? = null
    private var timer: Timer? = null
    init { transport.listener = this }

    @Volatile var phase: PairingPhase = PairingPhase.Idle
        private set

    fun start() {
        set(PairingPhase.Connecting)
        transport.start()
        timer = Timer(true).also {
            it.schedule(object : TimerTask() {
                override fun run() {
                    when (phase) {
                        is PairingPhase.Paired, PairingPhase.Rejected, is PairingPhase.Failed -> {}
                        else -> finish(PairingPhase.Failed("Pairing timed out. Show a new code on the Mac and try again."))
                    }
                }
            }, 120_000)
        }
    }

    fun cancel() = finish(PairingPhase.Idle)

    private fun set(p: PairingPhase) { if (phase != p) { phase = p; onPhase(p) } }

    private fun finish(p: PairingPhase) {
        timer?.cancel()
        transport.stop()
        set(p)
    }

    private fun sendRequest() = synchronized(lock) {
        if (requestSent) return
        requestSent = true
        val info = Common.DeviceInfo.newBuilder().setDeviceId(identity.deviceId).setKeys(identity.deviceKeys())
            .setName(deviceName).setPlatform(Common.Platform.PLATFORM_ANDROID).setAppVersion(appVersion)
        val body = Pairing.PairRequestBody.newBuilder().setClient(info).setHostDeviceId(invite.hostDeviceId)
            .setClientNonce(ByteString.copyFrom(clientNonce)).setTimestampMs(Clock.nowMs()).build()
        val req = PairingCrypto.makeRequest(body, identity, invite.inviteSecret)
        requestHash = PairingCrypto.requestHash(req.body.toByteArray())
        transport.sendPairing(invite.hostDeviceId, Pairing.PairingMessage.newBuilder().setRequest(req).build())
        set(PairingPhase.WaitingForHost)
    }

    private fun handle(relay: Signaling.PairingRelay) {
        if (relay.fromDeviceId != invite.hostDeviceId) return
        when (relay.message.kindCase) {
            Pairing.PairingMessage.KindCase.CHALLENGE -> try {
                val b = PairingCrypto.verifyChallenge(relay.message.challenge, invite.hostEd25519)
                if (b.clientDeviceId != identity.deviceId || b.hostDeviceId != invite.hostDeviceId) throw PairingException("malformed")
                // A challenge signed for another request (replayed by the server) is ignored: keep waiting.
                val c = PairingCrypto.ceremony(b.requestHash.toByteArray(), null, requestHash, null, invite.bindsCeremony)
                if (!requestSent || c == PairingCrypto.Ceremony.FOREIGN) return
                hostNonce = b.hostNonce.toByteArray()
                val shared = identity.sharedSecret(invite.hostX25519)
                set(PairingPhase.ShowCode(PairingCrypto.sas(shared, invite.inviteSecret, invite.hostEd25519,
                    identity.ed25519Public, hostNonce!!, clientNonce)))
            } catch (_: PairingException) {
                finish(PairingPhase.Failed("The Mac's reply didn't verify."))
            }
            Pairing.PairingMessage.KindCase.RESULT -> {
                val nonce = hostNonce
                val b = try { if (nonce == null) null else PairingCrypto.verifyResult(relay.message.result, invite.hostEd25519) } catch (_: PairingException) { null }
                if (b == null || b.clientDeviceId != identity.deviceId || b.hostDeviceId != invite.hostDeviceId) {
                    return finish(PairingPhase.Failed("The Mac's reply didn't verify."))
                }
                if (PairingCrypto.ceremony(b.requestHash.toByteArray(), b.hostNonce.toByteArray(), requestHash, nonce, invite.bindsCeremony) ==
                    PairingCrypto.Ceremony.FOREIGN) return
                if (!b.approved) return finish(PairingPhase.Rejected)
                // Keep the name the user saw in the invite, never the one in the signed result.
                val host = TrustedHost(invite.hostDeviceId, invite.hostEd25519, invite.hostX25519, invite.hostName,
                    ApiBasePolicy.allowed(invite.apiBase, debug = allowDevServer))
                if (!trust.add(host)) finish(PairingPhase.Failed("Couldn't save the paired Mac. Try pairing again.")) else finish(PairingPhase.Paired(host))
            }
            else -> {}
        }
    }

    override fun onState(state: SignalingState) {
        when (state) {
            is SignalingState.Connected ->
                if (state.role == Signaling.Role.ROLE_PAIRING_GUEST || state.role == Signaling.Role.ROLE_CLIENT) sendRequest()
            is SignalingState.Rejected -> finish(PairingPhase.Failed("The pairing code expired. Show a new one on the Mac."))
            else -> {}
        }
    }

    override fun onFrame(frame: Signaling.SignalingFrame) {
        when (frame.kindCase) {
            Signaling.SignalingFrame.KindCase.PAIRING -> handle(frame.pairing)
            Signaling.SignalingFrame.KindCase.WELCOME ->
                if (!frame.welcome.hostOnline) finish(PairingPhase.Failed("The Mac is offline."))
            Signaling.SignalingFrame.KindCase.KICK ->
                if (phase !is PairingPhase.Paired) finish(PairingPhase.Failed("The pairing window closed."))
            else -> {}
        }
    }
}
