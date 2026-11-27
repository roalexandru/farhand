import Foundation
import os
@preconcurrency import WebRTC

/// What the Mac host app plugs in: screen capture and input injection.
public protocol HostMediaProvider: AnyObject {
    /// nil when hosting is possible; otherwise why not (missing permissions, paused).
    func hostingBlockedReason() -> FHRejectReason?
    func startVideo(quality: FHVideoQuality, clientIsPhone: Bool) async throws -> HostVideo
    func updateVideo(quality: FHVideoQuality, clientIsPhone: Bool) -> QualityProfile?
    func stopVideo()
    func handle(input: FHChannelMessage, options: FHSessionOptions)
    func releaseAllInput()
}

public struct HostVideo {
    public var track: RTCVideoTrack
    public var display: FHDisplayInfo
    public var profile: QualityProfile

    public init(track: RTCVideoTrack, display: FHDisplayInfo, profile: QualityProfile) {
        self.track = track
        self.display = display
        self.profile = profile
    }
}

public enum HostSessionPhase: Equatable, Sendable {
    case idle
    case connecting(peer: TrustedPeer)
    case live(peer: TrustedPeer, since: Date)
}

public enum HostPairingPhase: Equatable, Sendable {
    case closed
    case showingCode(invite: PairingInvite, expires: Date)
    case confirming(clientName: String, clientID: String, sas: String)
    case finished(clientName: String)
    case failed(String)
}

public protocol HostServiceDelegate: AnyObject {
    func hostService(_ service: HostService, sessionDidChange phase: HostSessionPhase)
    func hostService(_ service: HostService, pairingDidChange phase: HostPairingPhase)
    func hostService(_ service: HostService, signalingDidChange state: SignalingState)
    /// Security log: a message that failed verification.
    func hostService(_ service: HostService, rejected error: PeerMessageError, from deviceID: String)
}

/// The host side of Farhand, independent of capture/injection details:
/// stays in its room, runs QR pairing, verifies every signed offer, runs one
/// WebRTC session at a time and routes input to the media provider.
public final class HostService: NSObject, @unchecked Sendable {
    public let identity: DeviceIdentity
    public let trust: TrustStore
    public weak var delegate: HostServiceDelegate?
    public weak var media: HostMediaProvider?
    public let queue = DispatchQueue(label: "farhand.host", qos: .userInteractive)
    /// Delegate callbacks are delivered here (main by default).
    public var delegateQueue: DispatchQueue = .main
    public var hostName: String
    public var apiBaseForInvites: String = ""
    public var paused = false

    private let api: APIClient?
    private let transport: SignalingTransport
    private let verifier: PeerMessageVerifier
    private let iceProvider: () async throws -> IceConfig
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "host")
    private let queueKey = DispatchSpecificKey<Bool>()

    // session state (queue)
    private var peerSession: PeerSession?
    private var sessionID = ""
    private var sessionPeer: TrustedPeer?
    private var sessionOptions = FHSessionOptions()
    private var clientIsPhone = false
    private var lastMoveSeq: UInt32?
    private var pendingRemoteCandidates: [FHIceCandidate] = []
    private var failTimer: DispatchWorkItem?
    /// When the last data-channel message arrived. Clients send a ping every second,
    /// so a long silence means the client is gone even if ICE hasn't noticed yet
    /// (a killed app sends no DTLS close, and ICE can take 30 s+ to call it failed).
    private var lastInbound = Date()
    private var heartbeatSeen = false
    /// Silence after which a heartbeat-capable client is treated as gone.
    public static var livenessTimeout: TimeInterval = 12
    private var statsTimer: DispatchSourceTimer?

    // pairing state (queue)
    private var inviteSecret: Data?
    private var pairingExpiry: Date?
    private var pendingClient: FHDeviceInfo?
    private var pairingTimer: DispatchWorkItem?

    public private(set) var sessionPhase: HostSessionPhase = .idle {
        didSet {
            guard sessionPhase != oldValue else { return }
            let p = sessionPhase
            delegateQueue.async { self.delegate?.hostService(self, sessionDidChange: p) }
        }
    }

    public private(set) var pairingPhase: HostPairingPhase = .closed {
        didSet {
            guard pairingPhase != oldValue else { return }
            let p = pairingPhase
            delegateQueue.async { self.delegate?.hostService(self, pairingDidChange: p) }
        }
    }

    /// Latest stats of the live session (refreshed every second).
    public private(set) var lastStats = SessionStats()

    public init(identity: DeviceIdentity, trust: TrustStore, transport: SignalingTransport, api: APIClient?,
                hostName: String, iceProvider: @escaping () async throws -> IceConfig) {
        self.identity = identity
        self.trust = trust
        self.transport = transport
        self.api = api
        self.hostName = hostName
        self.iceProvider = iceProvider
        self.verifier = PeerMessageVerifier(receiverID: identity.deviceID)
        super.init()
        queue.setSpecific(key: queueKey, value: true)
        transport.transportDelegate = self
    }

    public func start() { transport.start() }

    var transportStateForTests: SignalingState { transport.state }

    public func stop() {
        endSession(reason: .user)
        transport.stop()
    }

    public func reconnectSignaling() { transport.reconnectNow() }

    // MARK: - Pairing

    /// Shows a fresh QR invite and opens the server-side pairing window.
    public func openPairing(ttlSeconds: UInt32 = 300) {
        queue.async {
            let secret = Data.random(16)
            self.inviteSecret = secret
            self.pendingClient = nil
            let expiry = Date().addingTimeInterval(TimeInterval(ttlSeconds))
            self.pairingExpiry = expiry
            self.transport.setPairingWindow(ttlSeconds: ttlSeconds)
            let invite = PairingInvite(hostDeviceID: self.identity.deviceID, hostEd25519: self.identity.ed25519Public,
                                       hostX25519: self.identity.x25519Public, inviteSecret: secret, hostName: self.hostName,
                                       apiBase: self.apiBaseForInvites)
            self.pairingPhase = .showingCode(invite: invite, expires: expiry)
            self.pairingTimer?.cancel()
            let t = DispatchWorkItem { self.closePairingLocked() }
            self.pairingTimer = t
            self.queue.asyncAfter(deadline: .now() + .seconds(Int(ttlSeconds)), execute: t)
        }
    }

    public func closePairing() {
        queue.async { self.closePairingLocked() }
    }

    private func closePairingLocked() {
        pairingTimer?.cancel()
        inviteSecret = nil
        pendingClient = nil
        transport.setPairingWindow(ttlSeconds: 0)
        if case .finished = pairingPhase { return }
        pairingPhase = .closed
    }

    /// User clicked Approve for the code shown on both screens.
    public func approvePairing() {
        queue.async {
            guard let client = self.pendingClient else { return }
            Task {
                do {
                    try await self.api?.addPairing(client: client)
                    self.queue.async { self.finishPairing(client: client, approved: true) }
                } catch {
                    self.queue.async { self.pairingPhase = .failed("Couldn't register the pairing: \(error.localizedDescription)") }
                }
            }
        }
    }

    public func rejectPairing() {
        queue.async {
            guard let client = self.pendingClient else { return }
            self.finishPairing(client: client, approved: false)
        }
    }

    private func finishPairing(client: FHDeviceInfo, approved: Bool) {
        var body = FHPairResultBody()
        body.hostDeviceID = identity.deviceID
        body.clientDeviceID = client.deviceID
        body.approved = approved
        body.hostName = hostName
        if let result = try? PairingCrypto.signResult(body, identity: identity) {
            var m = FHPairingMessage()
            m.result = result
            transport.sendPairing(to: client.deviceID, m)
        }
        pendingClient = nil
        if approved {
            trust.add(TrustedPeer(deviceID: client.deviceID, ed25519: client.keys.ed25519, x25519: client.keys.x25519,
                                  name: client.name, platform: client.platform.rawValue))
            // One invite, one pairing: the secret is rotated by closing the window.
            pairingTimer?.cancel()
            inviteSecret = nil
            transport.setPairingWindow(ttlSeconds: 0)
            pairingPhase = .finished(clientName: client.name)
        } else {
            openPairing()
        }
    }

    private func handlePairing(_ relay: FHPairingRelay) {
        guard case .request(let req)? = relay.message.kind, let secret = inviteSecret else { return }
        guard pendingClient == nil else { return } // one at a time
        do {
            let body = try PairingCrypto.verifyRequest(req, inviteSecret: secret, hostDeviceID: identity.deviceID)
            guard body.client.deviceID == relay.fromDeviceID else { throw PairingError.deviceIDMismatch }
            let hostNonce = Data.random(16)
            var cb = FHPairChallengeBody()
            cb.hostDeviceID = identity.deviceID
            cb.clientDeviceID = body.client.deviceID
            cb.hostNonce = hostNonce
            var m = FHPairingMessage()
            m.challenge = try PairingCrypto.signChallenge(cb, identity: identity)
            transport.sendPairing(to: body.client.deviceID, m)
            let shared = try identity.sharedSecret(with: body.client.keys.x25519)
            let sas = PairingCrypto.sas(sharedSecret: shared, inviteSecret: secret, hostEd25519: identity.ed25519Public,
                                        clientEd25519: body.client.keys.ed25519, hostNonce: hostNonce, clientNonce: body.clientNonce)
            pendingClient = body.client
            pairingPhase = .confirming(clientName: body.client.name, clientID: body.client.deviceID, sas: sas)
        } catch {
            log.error("pair request rejected: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Revocation

    /// Removes a paired client locally and on the server, ending its session if live.
    public func revoke(_ deviceID: String) async throws {
        trust.remove(deviceID)
        queue.async {
            if self.sessionPeer?.deviceID == deviceID { self.endSessionLocked(reason: .revoked) }
        }
        try await api?.revokePairing(clientID: deviceID)
    }

    // MARK: - Sessions

    /// Ends the live session immediately (End button, hotkey, pause).
    public func endSession(reason: FHEndReason) {
        queue.async { self.endSessionLocked(reason: reason) }
    }

    /// Synchronous variant for the global hotkey: returns once the stream is stopped.
    public func endSessionNow(reason: FHEndReason) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            endSessionLocked(reason: reason)
        } else {
            queue.sync { endSessionLocked(reason: reason) }
        }
    }


    private func endSessionLocked(reason: FHEndReason) {
        guard let ps = peerSession else { return }
        failTimer?.cancel()
        failTimer = nil
        statsTimer?.cancel()
        statsTimer = nil
        ps.send(Channel.end(reason))
        if let peer = sessionPeer { sendSigned(to: peer.deviceID, .end(Self.end(reason))) }
        ps.close()
        peerSession = nil
        media?.releaseAllInput()
        media?.stopVideo()
        sessionPeer = nil
        sessionID = ""
        lastMoveSeq = nil
        heartbeatSeen = false
        sessionPhase = .idle
    }

    private static func end(_ r: FHEndReason) -> FHSessionEnd {
        var e = FHSessionEnd()
        e.reason = r
        return e
    }

    private func sendSigned(to deviceID: String, _ kind: FHPeerMessageBody.OneOf_Kind, session: String? = nil) {
        let body = PeerMessages.body(from: identity.deviceID, to: deviceID, sessionID: session ?? sessionID, kind: kind)
        guard let wire = try? PeerMessages.sign(body, with: identity) else { return }
        transport.relay(to: deviceID, payload: wire)
    }

    private func reject(_ deviceID: String, session: String, _ reason: FHRejectReason, _ msg: String = "") {
        var r = FHSessionReject()
        r.reason = reason
        r.message = msg
        sendSigned(to: deviceID, .reject(r), session: session)
    }

    private func handleRelay(_ relay: FHRelay) {
        let result = verifier.verify(relay.payload) { [trust] id in trust.key(for: id) }
        let body: FHPeerMessageBody
        switch result {
        case .failure(let err):
            log.error("rejected peer message from \(relay.fromDeviceID, privacy: .public): \(err.code, privacy: .public)")
            delegateQueue.async { self.delegate?.hostService(self, rejected: err, from: relay.fromDeviceID) }
            if err == .unknownSender { reject(relay.fromDeviceID, session: "", .notPaired) }
            return
        case .success(let b):
            body = b
        }
        // The signed sender must match the server-stamped sender.
        guard body.fromDeviceID == relay.fromDeviceID, let peer = trust.peer(body.fromDeviceID) else { return }

        switch body.kind {
        case .offer(let offer)?:
            handleOffer(offer, body: body, peer: peer)
        case .ice(let c)?:
            guard body.sessionID == sessionID, sessionPeer?.deviceID == peer.deviceID else { return }
            // Candidates can arrive while the peer connection is still being built.
            if let ps = peerSession { ps.addRemoteCandidate(c) } else { pendingRemoteCandidates.append(c) }
        case .end?:
            if body.sessionID == sessionID { endSessionLocked(reason: .user) }
        default:
            break
        }
    }

    private func handleOffer(_ offer: FHSessionOffer, body: FHPeerMessageBody, peer: TrustedPeer) {
        // ICE restart for the current session: renegotiate on the same connection.
        if offer.iceRestart, body.sessionID == sessionID, sessionPeer?.deviceID == peer.deviceID, let ps = peerSession {
            failTimer?.cancel()
            failTimer = nil
            lastInbound = Date()
            let sid = sessionID
            Task {
                do {
                    let sdp = try await ps.answer(offerSDP: offer.sdp)
                    self.queue.async {
                        var a = FHSessionAnswer()
                        a.sdp = sdp
                        self.sendSigned(to: peer.deviceID, .answer(a), session: sid)
                    }
                } catch {
                    self.log.error("ice restart answer failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return
        }
        if paused { return reject(peer.deviceID, session: body.sessionID, .hostPaused) }
        if let reason = media?.hostingBlockedReason() { return reject(peer.deviceID, session: body.sessionID, reason) }
        if peerSession != nil { endSessionLocked(reason: .replaced) }

        sessionID = body.sessionID
        sessionPeer = peer
        pendingRemoteCandidates.removeAll()
        sessionOptions = offer.options
        clientIsPhone = peer.platform == FHPlatform.ios.rawValue
        sessionPhase = .connecting(peer: peer)
        let sid = sessionID
        Task {
            do {
                var ice = try await self.iceProvider()
                if offer.options.forceRelay { ice.forceRelay = true }
                guard let media = self.media else { throw PeerSessionError.noPeerConnection }
                let video = try await media.startVideo(quality: offer.options.quality, clientIsPhone: self.clientIsPhone)
                let ready: PeerSession? = self.queue.sync {
                    guard self.sessionID == sid else { return nil }
                    let ps = PeerSession(role: .host, ice: ice, queue: self.queue, delegate: self)
                    ps.addVideoTrack(video.track, maxBitrateBps: video.profile.maxBitrateBps, maxFps: video.profile.fps)
                    self.peerSession = ps
                    self.lastInbound = Date()
                    self.heartbeatSeen = false
                    for c in self.pendingRemoteCandidates { ps.addRemoteCandidate(c) }
                    self.pendingRemoteCandidates.removeAll()
                    return ps
                }
                guard let ps = ready else { media.stopVideo(); return }
                let sdp = try await ps.answer(offerSDP: offer.sdp)
                self.queue.async {
                    guard self.sessionID == sid else { return }
                    var a = FHSessionAnswer()
                    a.sdp = sdp
                    a.display = video.display
                    self.sendSigned(to: peer.deviceID, .answer(a), session: sid)
                }
            } catch {
                self.queue.async {
                    self.log.error("offer failed: \(error.localizedDescription, privacy: .public)")
                    guard self.sessionID == sid else { return }
                    self.reject(peer.deviceID, session: sid, .unspecified, error.localizedDescription)
                    self.endSessionLocked(reason: .error)
                    if self.peerSession == nil { self.media?.stopVideo(); self.sessionPhase = .idle; self.sessionID = "" }
                }
            }
        }
    }

    private func handleChannel(_ msg: FHChannelMessage) {
        switch msg.kind {
        case .pointerMove(let m)?:
            if let last = lastMoveSeq, !Seq.isNewer(m.seq, than: last) { return }
            lastMoveSeq = m.seq
            media?.handle(input: msg, options: sessionOptions)
        case .pointerButton?, .scroll?, .key?, .text?, .releaseAll?, .clipboard?:
            media?.handle(input: msg, options: sessionOptions)
        case .ping(let p)?:
            var pong = FHLatencyPong()
            pong.id = p.id
            pong.echoedSentUs = p.sentUs
            var c = FHChannelMessage()
            c.pong = pong
            peerSession?.send(c)
        case .quality(let q)?:
            sessionOptions.quality = q
            if let profile = media?.updateVideo(quality: q, clientIsPhone: clientIsPhone) {
                peerSession?.applyEncoding(maxBitrateBps: profile.maxBitrateBps, maxFps: profile.fps)
            }
        case .end?:
            endSessionLocked(reason: .user)
        default:
            break
        }
    }

    /// Host -> client message (display changes, cursor, clipboard).
    public func sendToClient(_ msg: FHChannelMessage) {
        queue.async { self.peerSession?.send(msg) }
    }

    private func startStats() {
        statsTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, let ps = self.peerSession else { return }
            if self.heartbeatSeen, Date().timeIntervalSince(self.lastInbound) > Self.livenessTimeout {
                self.log.info("client silent for \(Self.livenessTimeout, privacy: .public) s; ending session")
                self.endSessionLocked(reason: .error)
                return
            }
            Task { let s = await ps.stats(); self.queue.async { self.lastStats = s } }
        }
        t.resume()
        statsTimer = t
    }
}

extension HostService: SignalingTransportDelegate {
    public func transport(_ transport: SignalingTransport, didChange state: SignalingState) {
        delegateQueue.async { self.delegate?.hostService(self, signalingDidChange: state) }
        if case .connected = state, let expiry = pairingExpiry, expiry > Date(), inviteSecret != nil {
            // Re-open the pairing window after a reconnect.
            self.transport.setPairingWindow(ttlSeconds: UInt32(max(1, expiry.timeIntervalSinceNow)))
        }
    }

    public func transport(_ transport: SignalingTransport, didReceive frame: FHSignalingFrame) {
        queue.async {
            switch frame.kind {
            case .relay(let r)?: self.handleRelay(r)
            case .pairing(let p)?: self.handlePairing(p)
            default: break
            }
        }
    }
}

extension HostService: PeerSessionDelegate {
    public func peer(_ session: PeerSession, didGenerate candidate: FHIceCandidate) {
        guard session === peerSession, let peer = sessionPeer else { return }
        sendSigned(to: peer.deviceID, .ice(candidate))
    }

    public func peer(_ session: PeerSession, didChange state: PeerLinkState) {
        guard session === peerSession, let peer = sessionPeer else { return }
        switch state {
        case .connected:
            failTimer?.cancel()
            failTimer = nil
            if case .live = sessionPhase {} else { sessionPhase = .live(peer: peer, since: Date()) }
            startStats()
        case .failed, .disconnected:
            // Give the client up to 30 s to ICE-restart (network switch) before ending.
            // disconnected -> failed must not restart the clock.
            guard failTimer == nil else { break }
            let t = DispatchWorkItem { [weak self] in self?.endSessionLocked(reason: .error) }
            failTimer = t
            queue.asyncAfter(deadline: .now() + 30, execute: t)
        case .closed:
            endSessionLocked(reason: .user)
        default:
            break
        }
    }

    public func peer(_ session: PeerSession, didReceive message: FHChannelMessage) {
        guard session === peerSession else { return }
        lastInbound = Date()
        if case .ping? = message.kind { heartbeatSeen = true }
        handleChannel(message)
    }

    public func peer(_ session: PeerSession, didReceiveVideoTrack track: RTCVideoTrack) {}

    public func peerChannelsDidOpen(_ session: PeerSession) {
        guard session === peerSession else { return }
        var status = FHHostStatus()
        status.paused = paused
        var c = FHChannelMessage()
        c.hostStatus = status
        session.send(c)
    }
}
