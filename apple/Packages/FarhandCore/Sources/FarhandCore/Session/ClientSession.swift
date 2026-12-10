import Foundation
import Network
import os
@preconcurrency import WebRTC

public enum ClientPhase: Equatable, Sendable {
    case idle
    case connecting(String)        // human-readable stage
    case live
    case reconnecting              // network changed; last frame stays on screen
    case ended(FHEndReason)
    case failed(String)
}

public protocol ClientSessionDelegate: AnyObject {
    func client(_ session: ClientSession, didChange phase: ClientPhase)
    func client(_ session: ClientSession, didReceiveVideo track: RTCVideoTrack)
    func client(_ session: ClientSession, didReceive message: FHChannelMessage)
    func client(_ session: ClientSession, didUpdate stats: SessionStats)
    /// Both data channels are open: messages sent from now on reach the host.
    func clientChannelsDidOpen(_ session: ClientSession)
    /// File transfer progress and results (README §6, Files).
    func client(_ session: ClientSession, fileEvent event: FileTransferEvent)
}

public extension ClientSessionDelegate {
    func clientChannelsDidOpen(_ session: ClientSession) {}
    func client(_ session: ClientSession, fileEvent event: FileTransferEvent) {}
}

/// Timing marks for the acceptance checks (first frame, recovery).
public struct ClientTimings: Sendable {
    public var connectStarted: Date?
    public var answerReceived: Date?
    public var channelsOpen: Date?
    public var firstFrame: Date?
    public var lastRecoveryStarted: Date?
    public var lastRecoveryMs: Double?
    /// Milliseconds from the start of the current recovery to each step (answer,
    /// connected, frame), to see which step makes a network switch slow.
    public var recoverySteps: [String: Double] = [:]
    public var lastRecoverySteps: [String: Double] = [:]

    mutating func markRecovery(_ step: String) {
        guard let s = lastRecoveryStarted, recoverySteps[step] == nil else { return }
        recoverySteps[step] = (Date().timeIntervalSince(s) * 1000).rounded()
    }

    public var firstFrameMs: Double? {
        guard let s = connectStarted, let f = firstFrame else { return nil }
        return f.timeIntervalSince(s) * 1000
    }
}

/// Client side of a Farhand session: signed offer/answer over the room,
/// WebRTC media + input channels, automatic ICE restart on network changes.
public final class ClientSession: NSObject, @unchecked Sendable {
    public let host: TrustedPeer
    public let identity: DeviceIdentity
    public weak var delegate: ClientSessionDelegate?
    public var delegateQueue: DispatchQueue = .main
    public let queue = DispatchQueue(label: "farhand.client", qos: .userInteractive)
    public var options = FHSessionOptions()

    private let transport: SignalingTransport
    private let iceProvider: () async throws -> IceConfig
    private let verifier: PeerMessageVerifier
    private var peerSession: PeerSession?
    private var sessionID = Data.random(16).hex
    private var offerSent = false
    private var pendingLocalCandidates: [FHIceCandidate] = []
    private var hostOnline = false
    private var iceConfig: IceConfig?
    private var started = false
    private var answerTimer: DispatchWorkItem?
    private var restartTimer: DispatchWorkItem?
    private var statsTimer: DispatchSourceTimer?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature = ""
    private var moveSeq: UInt32 = 0
    private var restarting = false
    /// When the last offer (new or restart) went out: the host refuses offers from one
    /// peer closer than 1 s apart (F-29).
    private var lastOfferSentAt: Date?
    /// "Busy" rejects retried since the last answer (`retryAfterBusy`).
    private var busyRetries = 0
    /// Retries of a "busy" reject before it fails, and the wait before each.
    static let busyRetryLimit = 2
    static var busyRetryDelay: TimeInterval = 1.5
    /// When the host answered the current ICE restart; nil until it does.
    private var restartAnsweredAt: Date?
    private var linkFailed = false
    /// A host before 0.1.11 said "not paired" without naming a session (queue).
    private var unpairedHint = false
    /// framesDecoded at the previous stats sample, to spot media flowing while reconnecting.
    private var lastFramesDecoded: Int64?
    private var heartbeatID: UInt64 = 0
    /// Tests turn this off to simulate a client that dies without saying goodbye.
    var heartbeatEnabled = true
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "client")
    /// session_quality for the current session (queue); nil once reported.
    private var quality: SessionQualityCollector?
    /// Network before the latest interface change, and a switch waiting for its recovery time (queue).
    private var lastSatisfiedNet: TelemetrySwitchNetwork?
    private var pendingSwitch: (from: TelemetrySwitchNetwork, to: TelemetrySwitchNetwork)?

    public private(set) var timings = ClientTimings()
    public private(set) var display: FHDisplayInfo?
    public private(set) var phase: ClientPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            let p = phase
            delegateQueue.async { self.delegate?.client(self, didChange: p) }
        }
    }

    public init(host: TrustedPeer, identity: DeviceIdentity, transport: SignalingTransport,
                iceProvider: @escaping () async throws -> IceConfig) {
        self.host = host
        self.identity = identity
        self.transport = transport
        self.iceProvider = iceProvider
        self.verifier = PeerMessageVerifier(receiverID: identity.deviceID)
        super.init()
        transport.transportDelegate = self
    }

    // MARK: - lifecycle

    public func connect() {
        queue.async {
            guard !self.started else { return }
            self.started = true
            self.timings = ClientTimings(connectStarted: Date())
            self.quality = SessionQualityCollector(role: .client, peerPlatform: TelemetryPeerPlatform(fhPlatform: self.host.platform),
                                                   kind: self.options.terminalOnly ? .terminal : .screen,
                                                   network: NetworkTypeMonitor.shared.current.sessionNetwork)
            self.pendingSwitch = nil
            self.unpairedHint = false
            self.phase = .connecting("Reaching \(self.host.name)…")
            self.transport.start()
            Task {
                do {
                    let ice = try await self.iceProvider()
                    self.queue.async { self.iceConfig = ice; self.tryOffer() }
                } catch {
                    let code: TelemetryErrorCode = (error as? APIError).map { $0.status == 401 || $0.status == 403 } == true ? .authFailed : .other
                    self.queue.async { self.fail("Couldn't get network config: \(error.localizedDescription)", code: code) }
                }
            }
            self.startPathMonitor()
        }
    }

    /// End from the client side (End button). Fast path over the data channel, then signed via the room.
    public func end() {
        queue.async { self.teardown(sendEnd: true, phase: .ended(.user), end: .user) }
    }

    /// Why the host ended the session, in its words (`SessionEnd.message`, sanitized);
    /// empty if it didn't say. Set before the `.ended` phase is reported.
    public var endMessage: String { endMessageLock.withLock { endMessage_ } }
    private var endMessage_ = ""
    private let endMessageLock = NSLock()

    private func noteEndMessage(_ e: FHSessionEnd) {
        let m = EndMessage.sanitized(e.message)
        endMessageLock.withLock { endMessage_ = m }
    }

    private func teardown(sendEnd: Bool, phase newPhase: ClientPhase, end: TelemetryEndReason) {
        reportQuality(end)
        answerTimer?.cancel()
        restartTimer?.cancel()
        statsTimer?.cancel()
        statsTimer = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        if sendEnd, let ps = peerSession {
            ps.send(Channel.releaseAll)
            ps.send(Channel.end(.user))
            var e = FHSessionEnd()
            e.reason = .user
            sendSigned(.end(e))
        }
        peerSession?.close()
        peerSession = nil
        transfer?.close()
        transfer = nil
        // Give the signed end a moment to leave before closing the socket.
        let t = transport
        queue.asyncAfter(deadline: .now() + 0.3) { t.stop() }
        started = false
        phase = newPhase
    }

    private func fail(_ message: String, code: TelemetryErrorCode, end: TelemetryEndReason = .error) {
        log.error("session failed: \(message, privacy: .public)")
        Telemetry.error(code)
        teardown(sendEnd: false, phase: .failed(message), end: end)
    }

    /// Sends session_quality once per session (queue).
    private func reportQuality(_ end: TelemetryEndReason) {
        guard let q = quality else { return }
        quality = nil
        pendingSwitch = nil
        for e in q.events(endReason: end, firstFrameMs: options.terminalOnly ? nil : timings.firstFrameMs) { Telemetry.record(e) }
        Telemetry.flushSoon()
    }

    /// network_switch for an interface change, once its recovery has a time (queue).
    private func reportSwitch(recoveryMs: Double) {
        guard let sw = pendingSwitch else { return }
        pendingSwitch = nil
        // The renderer keeps the last frame on screen through a recovery, so nothing goes black.
        Telemetry.record(.networkSwitch(from: sw.from, to: sw.to, recoveryMs: recoveryMs, blackFrames: 0))
    }

    /// The viewer's screen and resolution choice, for session_video. Cheap; call on change.
    public func noteView(_ v: SessionViewNote) {
        queue.async { self.quality?.note(view: v) }
    }

    // MARK: - input

    /// Absolute pointer position, normalized 0...1. Unreliable channel.
    public func move(x: Float, y: Float) {
        queue.async {
            self.moveSeq &+= 1
            self.peerSession?.send(Channel.move(seq: self.moveSeq, x: x, y: y), reliable: false)
        }
    }

    public func send(_ message: FHChannelMessage) {
        queue.async { self.peerSession?.send(message) }
    }

    // MARK: - files and displays

    /// Where files from the host are saved; nil refuses them. Set before connecting.
    public var incomingDirectory: URL?
    /// What the host said it supports (queue; also delivered as a HostFeatures message).
    public private(set) var hostFeatures = FHHostFeatures()
    private var transfer: FileTransfer?

    private func makeTransfer(_ ps: PeerSession) -> FileTransfer {
        let t = FileTransfer(space: .client, queue: queue, send: { [weak ps] in ps?.sendFile($0) ?? false },
                             bufferedAmount: { [weak ps] in ps?.filesBufferedAmount ?? 0 },
                             events: { [weak self] e in
                                 guard let self else { return }
                                 self.delegateQueue.async { self.delegate?.client(self, fileEvent: e) }
                             })
        t.incomingDirectory = { [weak self] in self?.incomingDirectory }
        // Only what this client asked for (security review S3).
        t.refusal = { [weak self] offer in
            guard let self else { return "The session ended." }
            return self.fileGate.refusal(for: offer, clipboardShared: self.options.clipboardSync)
        }
        return t
    }

    /// Which files the host may send right now (queue).
    private var fileGate = HostFileGate()

    /// Sends files to the host's Downloads folder.
    public func sendFiles(_ urls: [URL]) {
        queue.async { self.transfer?.send(urls.map { .file($0) }) }
    }

    /// Puts data (an image) on the host's clipboard.
    public func sendClipboard(_ data: Data, name: String, mimeType: String) {
        queue.async { self.transfer?.send([.data(data, name: name, mimeType: mimeType)], purpose: .clipboard) }
    }

    /// Asks the host for what is copied there: files arrive in `incomingDirectory`, an
    /// image as a clipboard event, text as a Clipboard message.
    public func requestHostClipboard() {
        var m = FHChannelMessage()
        m.fileRequest = FHFileRequest()
        queue.async {
            guard self.peerSession?.sendFile(m) == true else { return }
            self.fileGate.requested()
        }
    }

    /// Stops all transfers in both directions.
    public func cancelTransfers() {
        queue.async { self.transfer?.cancelAll() }
    }

    /// Switches the host to display `id` (from its DisplayList).
    public func selectDisplay(_ id: UInt32) {
        var d = FHSelectDisplay()
        d.displayID = id
        var m = FHChannelMessage()
        m.selectDisplay = d
        send(m)
    }

    /// Asks the host to run the captured display at `mode` (from DisplayList.modes); a
    /// zero-size mode goes back to the host's own resolution.
    public func setResolution(_ mode: FHDisplayMode) {
        var r = FHSetResolution()
        r.mode = mode
        var m = FHChannelMessage()
        m.setResolution = r
        send(m)
    }

    public func setQuality(_ preset: FHQualityPreset) {
        var q = FHVideoQuality()
        q.preset = preset
        options.quality = q
        var c = FHChannelMessage()
        c.quality = q
        send(c)
    }

    /// Manual "reconnect": ICE restart on the existing session (frozen frame stays up).
    public func reconnect() {
        queue.async {
            self.transport.reconnectNow()
            self.iceRestart(reason: "manual")
        }
    }

    /// Called by the renderer when the first decoded frame is drawn.
    public func markFirstFrame() {
        queue.async {
            if self.timings.firstFrame == nil { self.timings.firstFrame = Date() }
            if let r = self.timings.lastRecoveryStarted {
                self.timings.lastRecoveryMs = Date().timeIntervalSince(r) * 1000
                self.reportSwitch(recoveryMs: Date().timeIntervalSince(r) * 1000)
                self.timings.markRecovery("frame")
                self.timings.lastRecoverySteps = self.timings.recoverySteps
                self.timings.recoverySteps = [:]
                self.timings.lastRecoveryStarted = nil
            }
        }
    }

    // MARK: - negotiation (queue)

    /// True when the answer to an ICE restart comes from a different DTLS identity than the
    /// connection it restarts: Farhand restarted on the Mac and took the restart as a new
    /// session. Media would come back on the old connection, but its data channels belonged
    /// to the old process and never reopen, so input would be lost.
    static func hostRestarted(previousSDP: String?, answerSDP: String) -> Bool {
        guard let previousSDP, let old = PeerSession.dtlsFingerprint(previousSDP),
              let new = PeerSession.dtlsFingerprint(answerSDP) else { return false }
        return old != new
    }

    /// The Mac refused this offer as too soon: a new connection after `busyRetryDelay`,
    /// keeping the phase (and the frozen frame while reconnecting) (queue).
    private func retryAfterBusy(_ message: String) {
        log.info("host busy (\(message, privacy: .public)); trying again")
        answerTimer?.cancel()
        restarting = false
        peerSession?.close()
        peerSession = nil
        transfer?.close()
        transfer = nil
        pendingLocalCandidates.removeAll()
        sessionID = Data.random(16).hex
        queue.asyncAfter(deadline: .now() + Self.busyRetryDelay) { [weak self] in self?.tryOffer() }
    }

    /// Starts over on a new connection while staying in `.reconnecting` (the frozen frame
    /// stays up). A new session id keeps the host's end of its half-made session from ending
    /// this one (queue).
    private func reconnectFresh(_ old: PeerSession) {
        guard old === peerSession, started else { return }
        log.info("new connection: the host restarted or its channels closed")
        timings.markRecovery("fresh_connection")
        if case .reconnecting = phase {} else {
            timings.lastRecoveryStarted = timings.lastRecoveryStarted ?? Date()
            phase = .reconnecting
        }
        restartTimer?.cancel()
        answerTimer?.cancel()
        restarting = false
        old.close()
        peerSession = nil
        transfer?.close()
        transfer = nil
        pendingLocalCandidates.removeAll()
        sessionID = Data.random(16).hex
        // The restarted host counted the restart offer as a session offer; keep the new one
        // more than its 1 s minimum spacing after it.
        let wait = max(0, 1.2 - (lastOfferSentAt.map { Date().timeIntervalSince($0) } ?? 1.2))
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.tryOffer() }
        // recovered() cancels this once the new connection is up.
        let t = DispatchWorkItem { [weak self] in
            guard let self, case .reconnecting = self.phase else { return }
            self.fail("Lost the connection to \(self.host.name).", code: .signalingTimeout, end: .timeout)
        }
        restartTimer = t
        queue.asyncAfter(deadline: .now() + 20, execute: t)
    }

    private func tryOffer() {
        guard started, peerSession == nil, hostOnline, let ice = iceConfig else { return }
        if case .connected(let role) = transport.state, role != .client {
            return fail(role == .pairingGuest ? Self.serviceSaysNotPaired(host.name) : "Unexpected role", code: .authFailed)
        }
        var ice2 = ice
        if options.forceRelay { ice2.forceRelay = true }
        options.forceRelay = ice2.forceRelay
        let ps = PeerSession(role: .client, ice: ice2, queue: queue, delegate: self)
        peerSession = ps
        transfer = makeTransfer(ps)
        offerSent = false
        if case .reconnecting = phase {} else { phase = .connecting("Starting secure session…") }
        var opts = options
        opts.clientName = DeviceName.chosen() ?? ""
        Task {
            do {
                let sdp = try await ps.makeOffer()
                self.queue.async {
                    guard self.peerSession === ps else { return }
                    var o = FHSessionOffer()
                    o.sdp = sdp
                    o.options = opts
                    self.sendSigned(.offer(o))
                    self.lastOfferSentAt = Date()
                    self.offerSent = true
                    for c in self.pendingLocalCandidates { self.sendSigned(.ice(c)) }
                    self.pendingLocalCandidates.removeAll()
                    self.armAnswerTimer()
                }
            } catch {
                self.queue.async { self.fail("Couldn't start WebRTC: \(error.localizedDescription)", code: .other) }
            }
        }
    }

    /// How long the host has to answer an offer.
    static var answerTimeout: TimeInterval = 10

    private func armAnswerTimer() {
        answerTimer?.cancel()
        let t = DispatchWorkItem { [weak self] in
            guard let self, self.timings.answerReceived == nil else { return }
            self.fail(self.unpairedHint
                      ? "\(self.host.name) didn't answer. It may no longer have this device paired: if this keeps happening, pair again from the Mac."
                      : "\(self.host.name) didn't answer. Is Farhand running there?", code: .signalingTimeout, end: .timeout)
        }
        answerTimer = t
        queue.asyncAfter(deadline: .now() + Self.answerTimeout, execute: t)
    }

    private func iceRestart(reason: String) {
        guard let ps = peerSession, !restarting, timings.answerReceived != nil else { return }
        restarting = true
        restartAnsweredAt = nil
        // Frames decoded before the old path died must not count as recovery: the next
        // stats sample becomes the baseline, and only frames after it end the reconnect.
        lastFramesDecoded = nil
        log.info("ICE restart: \(reason, privacy: .public)")
        if timings.lastRecoveryStarted == nil { timings.lastRecoveryStarted = Date(); timings.recoverySteps = [:] }
        timings.markRecovery(reason == "retry" ? "retry" : "restart_\(reason.replacingOccurrences(of: " ", with: "_"))")
        phase = .reconnecting
        let opts = options
        Task {
            do {
                let sdp = try await ps.makeOffer(iceRestart: true)
                self.queue.async {
                    var o = FHSessionOffer()
                    o.sdp = sdp
                    o.iceRestart = true
                    o.options = opts
                    self.sendSigned(.offer(o))
                    self.lastOfferSentAt = Date()
                }
            } catch {
                self.queue.async { self.restarting = false }
            }
        }
        // If no recovery within 30 s, give up (host does the same).
        restartTimer?.cancel()
        let t = DispatchWorkItem { [weak self] in
            guard let self, case .reconnecting = self.phase else { return }
            self.fail("Lost connection to \(self.host.name).", code: .iceFailed, end: .network)
        }
        restartTimer = t
        queue.asyncAfter(deadline: .now() + 30, execute: t)
        scheduleRestartCheck()
    }

    /// Checks every 4 s while reconnecting. A new restart only goes out when this one
    /// is stuck: unanswered (offer or answer lost), failed, or answered long ago. Restarting
    /// while ICE is still checking the new path throws that progress away, which is what
    /// pushed Wi-Fi → cellular recovery past 5 s (queue).
    private func scheduleRestartCheck() {
        queue.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, case .reconnecting = self.phase else { return }
            let answeredAgo = self.restartAnsweredAt.map { Date().timeIntervalSince($0) }
            if Self.shouldRetryRestart(answeredAgo: answeredAgo, linkFailed: self.linkFailed) {
                self.restarting = false
                self.iceRestart(reason: "retry")
            } else {
                self.scheduleRestartCheck()
            }
        }
    }

    static func shouldRetryRestart(answeredAgo: TimeInterval?, linkFailed: Bool) -> Bool {
        if linkFailed { return true }
        guard let answeredAgo else { return true }
        return answeredAgo >= 8
    }

    private func recovered(_ session: PeerSession) {
        guard session === peerSession else { return }
        restarting = false
        restartTimer?.cancel()
        phase = .live
        startStats()
        // A terminal session draws no frames, so its recovery ends here.
        if options.terminalOnly, let r = timings.lastRecoveryStarted {
            timings.lastRecoveryMs = Date().timeIntervalSince(r) * 1000
            reportSwitch(recoveryMs: Date().timeIntervalSince(r) * 1000)
            timings.lastRecoveryStarted = nil
        }
        if timings.lastRecoveryStarted != nil {
            // Recovery completes when frames flow again; ask for a keyframe to speed it up.
            session.send(Channel.keyframeRequest)
        }
    }

    /// WebRTC often moves to a new path on its own after a network switch (continual
    /// gathering) without the connection ever leaving "connected", so neither a fresh
    /// connected event nor the restart's answer ends the reconnect. Frames decoding
    /// on a connected link is proof enough (queue).
    private func checkMediaRecovery(_ ps: PeerSession, framesDecoded: Int64) {
        defer { lastFramesDecoded = framesDecoded }
        guard ps === peerSession, case .reconnecting = phase else { return }
        if Self.mediaRecovered(previousFrames: lastFramesDecoded, frames: framesDecoded, linkConnected: ps.isConnected) {
            log.info("recovered: frames flowing on a connected link")
            timings.markRecovery("media")
            recovered(ps)
        }
    }

    static func mediaRecovered(previousFrames: Int64?, frames: Int64, linkConnected: Bool) -> Bool {
        guard linkConnected, let prev = previousFrames else { return false }
        return frames > prev
    }

    private func sendSigned(_ kind: FHPeerMessageBody.OneOf_Kind) {
        let body = PeerMessages.body(from: identity.deviceID, to: host.deviceID, sessionID: sessionID, kind: kind)
        guard let wire = try? PeerMessages.sign(body, with: identity) else { return }
        transport.relay(to: host.deviceID, payload: wire)
    }

    private func handleRelay(_ relay: FHRelay) {
        let result = verifier.verify(relay.payload) { [host] id in id == host.deviceID ? host.ed25519 : nil }
        guard case .success(let body) = result, body.fromDeviceID == relay.fromDeviceID else {
            if case .failure(let e) = result { log.error("dropped peer message: \(e.code, privacy: .public)") }
            return
        }
        // Only messages for the session this client started. An empty id is no wildcard
        // (F-18): a host before 0.1.11 signed "not paired" that way, and a message that
        // fits any session can be replayed into any. It now only changes what the user
        // reads if the Mac then stays silent.
        guard body.sessionID == sessionID else {
            if body.sessionID.isEmpty, case .reject(let r)? = body.kind, r.reason == .notPaired { unpairedHint = true }
            return
        }
        switch body.kind {
        case .answer(let a)?:
            guard let ps = peerSession else { return }
            busyRetries = 0
            if timings.answerReceived == nil {
                timings.answerReceived = Date()
                answerTimer?.cancel()
                if a.hasDisplay { display = a.display }
                phase = .connecting(options.terminalOnly ? "Opening terminal…" : "Connecting video…")
            }
            let isRestart = restarting
            if isRestart { restartAnsweredAt = Date(); timings.markRecovery("answer") }
            if isRestart, Self.hostRestarted(previousSDP: ps.remoteSDP, answerSDP: a.sdp) {
                return reconnectFresh(ps)
            }
            Task {
                do {
                    try await ps.applyAnswer(sdp: a.sdp)
                    // An ICE restart on a link that never dropped doesn't produce a new
                    // "connected" event, so finish recovery here.
                    if isRestart, ps.isConnected { self.queue.async { self.recovered(ps) } }
                } catch {
                    self.queue.async { self.fail("Bad answer from host: \(error.localizedDescription)", code: .other) }
                }
            }
        case .ice(let c)?:
            peerSession?.addRemoteCandidate(c)
        case .reject(let r)?:
            // Signed by the Mac, for this very session: it no longer trusts this device.
            // The paired-Macs list marks it "No longer paired" (F-34).
            if r.reason == .notPaired {
                NotificationCenter.default.post(name: Self.hostSaidNotPaired, object: nil, userInfo: [Self.hostIDKey: host.deviceID])
            }
            // "Busy" is the Mac's offer throttle (at least 1 s apart, 6 a minute): coming
            // back from the background, a restart and a new connection can land too close
            // together. Try again shortly instead of failing (2026-12-09: 9 such failures).
            if r.reason == .busy, busyRetries < Self.busyRetryLimit {
                busyRetries += 1
                return retryAfterBusy(r.message)
            }
            fail(Self.describe(r), code: Self.errorCode(r), end: r.reason == .notPaired ? .revoked : .error)
        case .end(let e)?:
            noteEndMessage(e)
            teardown(sendEnd: false, phase: .ended(e.reason), end: TelemetryEndReason(remote: e.reason))
        default:
            break
        }
    }

    /// What the signaling service says about this device (a kick, a 403, the role it
    /// assigned). Unlike a reject, the Mac didn't sign it, so the words name the service
    /// and don't tell the user to act on the Mac's authority.
    /// Posted (on the session queue) when the host itself, in a signed reject for this
    /// session, says this device isn't paired any more. `userInfo[hostIDKey]` is its device ID.
    public static let hostSaidNotPaired = Notification.Name("FarhandHostSaidNotPaired")
    public static let hostIDKey = "hostID"

    static func serviceSaysRemoved(_ host: String) -> String {
        "The Farhand service reports that this device was removed from \(host). If you didn't remove it, try again later."
    }

    static func serviceSaysNotPaired(_ host: String) -> String {
        "The Farhand service reports that this device isn't paired with \(host). If it should be, try again later."
    }

    static func errorCode(_ r: FHSessionReject) -> TelemetryErrorCode {
        switch r.reason {
        case .notPaired: .authFailed
        case .permissionsMissing: .permissionMissing
        case .busy: .hostBusy
        default: .other
        }
    }

    static func describe(_ r: FHSessionReject) -> String {
        switch r.reason {
        case .notPaired: "This device is no longer paired. Pair again from the Mac."
        case .hostPaused: "Hosting is paused on that Mac."
        case .permissionsMissing: "That Mac needs Screen Recording and Accessibility permission."
        case .busy: r.message.isEmpty ? "That Mac is busy." : r.message
        default: r.message.isEmpty ? "The Mac refused the connection." : r.message
        }
    }

    // MARK: - network changes

    private func startPathMonitor() {
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let sig = path.availableInterfaces.map { "\($0.type)-\($0.name)" }.joined(separator: ",") + "|\(path.status)"
            let net = TelemetrySwitchNetwork(path: path)
            self.queue.async {
                defer {
                    self.lastPathSignature = sig
                    if net != .none { self.lastSatisfiedNet = net }
                }
                if self.lastPathSignature.isEmpty, net != .none { self.quality?.network = net.sessionNetwork }
                guard !self.lastPathSignature.isEmpty, sig != self.lastPathSignature, path.status == .satisfied else { return }
                // Interface set changed (Wi-Fi <-> cellular): refresh signaling + ICE right away.
                self.transport.reconnectNow()
                if self.peerSession != nil, self.timings.answerReceived != nil {
                    if self.pendingSwitch == nil { self.pendingSwitch = (self.lastSatisfiedNet ?? .unknown, net) } else { self.pendingSwitch?.to = net }
                    self.iceRestart(reason: "path change")
                }
            }
        }
        m.start(queue: queue)
        pathMonitor = m
    }

    private func startStats() {
        guard statsTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, let ps = self.peerSession else { return }
            // Heartbeat: lets the host notice a client that vanished without a goodbye.
            if self.heartbeatEnabled {
                self.heartbeatID &+= 1
                ps.send(Channel.ping(id: self.heartbeatID))
            }
            Task {
                let s = await ps.stats()
                self.queue.async {
                    self.checkMediaRecovery(ps, framesDecoded: s.framesDecoded)
                    if self.peerSession === ps { self.quality?.add(s) }
                }
                self.delegateQueue.async { self.delegate?.client(self, didUpdate: s) }
            }
        }
        t.resume()
        statsTimer = t
    }
}

extension ClientSession: SignalingTransportDelegate {
    public func transport(_ transport: SignalingTransport, didChange state: SignalingState) {
        queue.async {
            switch state {
            case .rejected(let why):
                self.fail(why == "revoked" ? Self.serviceSaysRemoved(self.host.name) : Self.serviceSaysNotPaired(self.host.name),
                          code: .authFailed, end: .revoked)
            case .reconnecting:
                if case .connecting = self.phase { self.phase = .connecting("Reaching \(self.host.name)…") }
            default:
                break
            }
        }
    }

    public func transport(_ transport: SignalingTransport, didReceive frame: FHSignalingFrame) {
        queue.async {
            switch frame.kind {
            case .welcome(let w)?:
                self.hostOnline = w.hostOnline
                if !w.hostOnline, self.peerSession == nil { self.phase = .connecting("Waiting for \(self.host.name) to come online…") }
                self.tryOffer()
            case .presence(let p)?:
                if p.peer.deviceID == self.host.deviceID {
                    self.hostOnline = p.online
                    self.tryOffer()
                }
            case .relay(let r)?:
                self.handleRelay(r)
            default:
                break
            }
        }
    }
}

extension ClientSession: PeerSessionDelegate {
    public func peer(_ session: PeerSession, didGenerate candidate: FHIceCandidate) {
        guard session === peerSession else { return }
        if offerSent { sendSigned(.ice(candidate)) } else { pendingLocalCandidates.append(candidate) }
    }

    public func peer(_ session: PeerSession, didChange state: PeerLinkState) {
        guard session === peerSession else { return }
        switch state {
        case .connected:
            timings.markRecovery("connected")
            linkFailed = false
            recovered(session)
        case .disconnected:
            timings.markRecovery("ice_disconnected")
            // Brief blips are common; restart if not back within a second.
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.peerSession === session else { return }
                if case .live = self.phase { self.iceRestart(reason: "disconnected") }
            }
        case .failed:
            // While a restart is in flight, the next 4 s check sees this and retries.
            linkFailed = true
            iceRestart(reason: "failed")
        case .closed:
            if case .live = phase { teardown(sendEnd: false, phase: .ended(.unspecified), end: .peer) }
        default:
            break
        }
    }

    public func peer(_ session: PeerSession, didReceive message: FHChannelMessage) {
        guard session === peerSession else { return }
        switch message.kind {
        case .end(let e)?:
            noteEndMessage(e)
            teardown(sendEnd: false, phase: .ended(e.reason), end: TelemetryEndReason(remote: e.reason))
            return
        case .display(let d)?:
            display = d
        case .hostFeatures(let f)?:
            hostFeatures = f
        case .fileOffer?, .fileChunk?, .fileEnd?, .fileCancel?:
            // Validated like everything the host sends to the client's disk.
            guard let m = ChannelValidator.validate(message) else { return }
            switch m.kind {
            case .fileChunk?, .fileEnd?: fileGate.activity()
            case .fileCancel(let c)? where c.id == 0: fileGate.answered()   // "nothing to send"
            default: break
            }
            transfer?.handle(m)
            return
        default:
            break
        }
        delegateQueue.async { self.delegate?.client(self, didReceive: message) }
    }

    public func peer(_ session: PeerSession, didReceiveVideoTrack track: RTCVideoTrack) {
        delegateQueue.async { self.delegate?.client(self, didReceiveVideo: track) }
    }

    public func peerReliableChannelDidClose(_ session: PeerSession) {
        guard session === peerSession else { return }
        switch phase {
        case .live, .reconnecting: reconnectFresh(session)
        default: break
        }
    }

    public func peerChannelsDidOpen(_ session: PeerSession) {
        guard session === peerSession else { return }
        if timings.channelsOpen == nil { timings.channelsOpen = Date() }
        delegateQueue.async { self.delegate?.clientChannelsDidOpen(self) }
    }
}
