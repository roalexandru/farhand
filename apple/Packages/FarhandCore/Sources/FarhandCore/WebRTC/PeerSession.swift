import Foundation
import os
import SwiftProtobuf
@preconcurrency import WebRTC

public enum PeerRole: Sendable { case host, client }

/// Debug builds: set FARHAND_DEBUG=1 to print WebRTC negotiation details to stderr
/// (unbuffered, so lines reach a redirected log file immediately). Release builds never
/// print them: the lines hold ICE candidates (addresses), and any process that starts the
/// app chooses its environment.
#if DEBUG
let farhandDebug = ProcessInfo.processInfo.environment["FARHAND_DEBUG"] == "1"
#else
let farhandDebug = false
#endif
public func debugLog(_ s: @autoclosure () -> String) {
    guard farhandDebug else { return }
    let t = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
    FileHandle.standardError.write(Data("[farhand \(t)] \(s())\n".utf8))
}

public enum PeerLinkState: Equatable, Sendable {
    case new, connecting, connected, disconnected, failed, closed
}

public protocol PeerSessionDelegate: AnyObject {
    func peer(_ session: PeerSession, didGenerate candidate: FHIceCandidate)
    func peer(_ session: PeerSession, didChange state: PeerLinkState)
    func peer(_ session: PeerSession, didReceive message: FHChannelMessage)
    func peer(_ session: PeerSession, didReceiveVideoTrack track: RTCVideoTrack)
    func peerChannelsDidOpen(_ session: PeerSession)
    /// The reliable channel closed after it had opened (the peer's SCTP side went away).
    func peerReliableChannelDidClose(_ session: PeerSession)
}

public extension PeerSessionDelegate {
    func peerReliableChannelDidClose(_ session: PeerSession) {}
}

public enum PeerSessionError: Error {
    case noPeerConnection
    case sdp(String)
}

/// Channel labels (protocol README §6).
public enum ChannelLabel {
    public static let unreliable = "fh-u"
    public static let reliable = "fh-r"
    /// File transfer (optional; README §6, Files).
    public static let files = "fh-f"
}

/// Which data channel a message goes on.
public enum ChannelKind: Sendable { case unreliable, reliable, files }

/// libwebrtc advertises H.264 level 3.1 (max 1280x720), which makes VideoToolbox
/// refuse larger frames and WebRTC silently fall back to VP8. Raise the level to
/// 5.2 (up to 4096x2304@60) in both local and remote descriptions.
public enum H264SDP {
    public static let targetLevel = "34" // level 5.2

    public static func raiseLevel(_ sdp: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "profile-level-id=([0-9a-fA-F]{4})([0-9a-fA-F]{2})") else { return sdp }
        let ns = sdp as NSString
        var out = sdp
        for m in re.matches(in: sdp, range: NSRange(location: 0, length: ns.length)).reversed() {
            let profile = ns.substring(with: m.range(at: 1))
            let level = Int(ns.substring(with: m.range(at: 2)), radix: 16) ?? 0
            guard level < 0x34 else { continue }
            out = (out as NSString).replacingCharacters(in: m.range, with: "profile-level-id=\(profile)\(targetLevel)")
        }
        return out
    }
}

/// Shared WebRTC factory. H.264 via VideoToolbox (hardware) is the preferred codec.
/// This SDK only takes field trials through the deprecated global initializer (its
/// replacement isn't exposed to Objective-C/Swift). Calling it through a protocol keeps
/// the build warning-free; it must run before the factory is created.
private protocol FieldTrialsApplying { static func apply(_ trials: [String: String]) }
private enum FieldTrials: FieldTrialsApplying {
    @available(*, deprecated)
    static func apply(_ trials: [String: String]) { RTCInitFieldTrialDictionary(trials) }
}

public enum WebRTCEngine {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _factory: RTCPeerConnectionFactory?
    /// Tests on a single machine use the loopback adapter (sandboxed CI may block LAN UDP).
    /// Must be set before the first use of `factory`.
    nonisolated(unsafe) public static var useLoopbackAdapter = false
    /// Applied once, before the factory is created.
    public static let fieldTrials = ["WebRTC-ForcePlayoutDelay": "min_ms:0,max_ms:40"]

    public static var factory: RTCPeerConnectionFactory {
        lock.lock(); defer { lock.unlock() }
        if let f = _factory { return f }
        RTCInitializeSSL()
        // Remote control favours latency over smoothness: cap the receiver's playout
        // delay so frames render as soon as they decode instead of sitting in a
        // smoothing buffer (measured 91–93 ms on an iPhone over Wi-Fi with a 6 ms RTT).
        // min 0 also selects libwebrtc's low-latency renderer.
        (FieldTrials.self as FieldTrialsApplying.Type).apply(WebRTCEngine.fieldTrials)
        let enc = RTCDefaultVideoEncoderFactory()
        let dec = RTCDefaultVideoDecoderFactory()
        // Put H.264 first among the built-in codecs; HEVC (ours) goes ahead of it.
        if let h264 = enc.supportedCodecs().first(where: { $0.name == kRTCVideoCodecH264Name }) { enc.preferredCodec = h264 }
        let f = RTCPeerConnectionFactory(encoderFactory: KeyframeOnRequestEncoderFactory(base: enc),
                                         decoderFactory: FarhandDecoderFactory(base: dec))
        if useLoopbackAdapter {
            let o = RTCPeerConnectionFactoryOptions()
            o.ignoreLoopbackNetworkAdapter = false
            o.ignoreWiFiNetworkAdapter = true
            o.ignoreEthernetNetworkAdapter = true
            o.ignoreVPNNetworkAdapter = true
            f.setOptions(o)
        }
        _factory = f
        return f
    }
}

/// One WebRTC peer connection plus Farhand's two data channels.
public final class PeerSession: NSObject, @unchecked Sendable {
    public let role: PeerRole
    public weak var delegate: PeerSessionDelegate?
    public let queue: DispatchQueue
    public let forceRelay: Bool
    private var pc: RTCPeerConnection?
    private var unreliable: RTCDataChannel?
    private var reliable: RTCDataChannel?
    private var files: RTCDataChannel?
    private var pendingCandidates: [RTCIceCandidate] = []
    /// Read on `queue` (tests).
    var pendingCandidateCountForTests: Int { pendingCandidates.count }
    private var hasRemoteDescription = false
    private var channelsOpened = false
    private var videoSender: RTCRtpSender?
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "peer")

    public init(role: PeerRole, ice: IceConfig, queue: DispatchQueue, delegate: PeerSessionDelegate?) {
        self.role = role
        self.queue = queue
        self.delegate = delegate
        self.forceRelay = ice.forceRelay
        super.init()

        let config = RTCConfiguration()
        config.iceServers = ice.servers.map { RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential) }
        config.iceTransportPolicy = ice.forceRelay ? .relay : .all
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.continualGatheringPolicy = .gatherContinually   // pick up new interfaces (Wi-Fi <-> cellular)
        config.tcpCandidatePolicy = .enabled
        config.keyType = .ECDSA
        config.iceCandidatePoolSize = 1
        config.iceConnectionReceivingTimeout = 3000             // notice a dead path fast
        config.iceBackupCandidatePairPingInterval = 2000
        // Keep a relay allocation per network (Wi-Fi and cellular) instead of pruning to
        // the best one, so a cellular relay pair is already there when Wi-Fi drops.
        config.shouldPruneTurnPorts = false
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: ["DtlsSrtpKeyAgreement": "true"])
        pc = WebRTCEngine.factory.peerConnection(with: config, constraints: constraints, delegate: self)

        if role == .client {
            let u = RTCDataChannelConfiguration()
            u.isOrdered = false
            u.maxRetransmits = 0
            unreliable = pc?.dataChannel(forLabel: ChannelLabel.unreliable, configuration: u)
            let r = RTCDataChannelConfiguration()
            r.isOrdered = true
            reliable = pc?.dataChannel(forLabel: ChannelLabel.reliable, configuration: r)
            let f = RTCDataChannelConfiguration()
            f.isOrdered = true
            files = pc?.dataChannel(forLabel: ChannelLabel.files, configuration: f)
            unreliable?.delegate = self
            reliable?.delegate = self
            files?.delegate = self

            let tInit = RTCRtpTransceiverInit()
            tInit.direction = .recvOnly
            // RTX stays in the offer: an older or HEVC-less host answers H.264 with it, as before.
            if let t = pc?.addTransceiver(of: .video, init: tInit) { Self.preferCodecs(t, dropRTX: false) }
        }
    }

    deinit {
        pc?.close()
    }

    // MARK: - Host side

    private var pendingVideo: (track: RTCVideoTrack, maxBitrateBps: Int, maxFps: Int)?

    /// Host: the screen track to send. It is attached to the video transceiver
    /// the client's offer creates (see `answer`), so it's negotiated on that m-line.
    public func addVideoTrack(_ track: RTCVideoTrack, maxBitrateBps: Int, maxFps: Int) {
        pendingVideo = (track, maxBitrateBps, maxFps)
    }

    private func attachPendingVideo() {
        guard let pc, let v = pendingVideo else { return }
        pendingVideo = nil
        guard let t = pc.transceivers.first(where: { $0.mediaType == .video }) else {
            log.error("offer has no video m-line")
            return
        }
        t.sender.track = v.track
        t.sender.streamIds = ["screen"]
        t.setDirection(.sendOnly, error: nil)
        // The answer picks H.265 only if the offer has it; only then is RTX left out.
        let offerHasHEVC = pc.remoteDescription?.sdp.contains(" \(HEVCSupport.codecName)/90000") ?? false
        Self.preferCodecs(t, dropRTX: HEVCSupport.enabled && offerHasHEVC)
        videoSender = t.sender
        applyEncoding(maxBitrateBps: v.maxBitrateBps, maxFps: v.maxFps)
    }

    public func applyEncoding(maxBitrateBps: Int, maxFps: Int) {
        guard let sender = videoSender else { return }
        let params = sender.parameters
        for e in params.encodings {
            e.maxBitrateBps = NSNumber(value: maxBitrateBps)
            e.minBitrateBps = NSNumber(value: min(500_000, maxBitrateBps / 4))
            e.maxFramerate = NSNumber(value: maxFps)
            e.networkPriority = .high
        }
        // Screens: keep text sharp, drop frames before resolution.
        params.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
        sender.parameters = params
    }

    /// Host: apply the signed offer and produce the answer SDP.
    public func answer(offerSDP: String) async throws -> String {
        guard let pc else { throw PeerSessionError.noPeerConnection }
        try await setRemote(RTCSessionDescription(type: .offer, sdp: H264SDP.raiseLevel(ICECandidateLine.removingUnacceptableCandidates(fromSDP: offerSDP))))
        attachPendingVideo()
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let answer: RTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            pc.answer(for: constraints) { sdp, err in
                if let sdp { cont.resume(returning: sdp) } else { cont.resume(throwing: err ?? PeerSessionError.sdp("no answer")) }
            }
        }
        try await setLocal(RTCSessionDescription(type: .answer, sdp: H264SDP.raiseLevel(answer.sdp)))
        debugLog("answer m-lines: \((pc.localDescription?.sdp ?? "").components(separatedBy: "\r\n").filter { $0.hasPrefix("m=") || $0.hasPrefix("a=rtpmap") || $0.hasPrefix("a=extmap") || $0.hasPrefix("a=fmtp:35") || $0.hasPrefix("a=rtcp-fb:35") }.prefix(30))")
        debugLog("encoder codecs: \(RTCDefaultVideoEncoderFactory().supportedCodecs().map { "\($0.name) \($0.parameters)" })")
        return pc.localDescription?.sdp ?? answer.sdp
    }

    // MARK: - Client side

    public func makeOffer(iceRestart: Bool = false) async throws -> String {
        guard let pc else { throw PeerSessionError.noPeerConnection }
        if iceRestart { pc.restartIce() }
        let constraints = RTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveVideo": "true"],
                                              optionalConstraints: iceRestart ? ["IceRestart": "true"] : nil)
        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            pc.offer(for: constraints) { sdp, err in
                if let sdp { cont.resume(returning: sdp) } else { cont.resume(throwing: err ?? PeerSessionError.sdp("no offer")) }
            }
        }
        try await setLocal(RTCSessionDescription(type: .offer, sdp: H264SDP.raiseLevel(offer.sdp)))
        debugLog("offer m-lines: \((pc.localDescription?.sdp ?? "").components(separatedBy: "\r\n").filter { $0.hasPrefix("m=") || $0.hasPrefix("a=rtpmap") }.prefix(8))")
        return pc.localDescription?.sdp ?? offer.sdp
    }

    public func applyAnswer(sdp: String) async throws {
        try await setRemote(RTCSessionDescription(type: .answer, sdp: H264SDP.raiseLevel(ICECandidateLine.removingUnacceptableCandidates(fromSDP: sdp))))
    }

    // MARK: - Both

    public func addRemoteCandidate(_ c: FHIceCandidate) {
        guard !c.candidate.isEmpty else { return }
        // Peer-supplied: bound the size and the m-line index before libwebrtc sees it
        // (a plain Int32(_:) traps above Int32.max; security review F-15).
        guard c.candidate.utf8.count <= ChannelLimits.maxCandidateLength, c.sdpMid.utf8.count <= 64,
              let mLine = ChannelValidator.mLineIndex(c.sdpMlineIndex) else {
            log.error("dropped malformed remote ICE candidate")
            return
        }
        // Signed by a paired peer, but it still chooses where our connectivity checks go:
        // never to this device itself, multicast or broadcast (security review F-44).
        guard ICECandidateLine(c.candidate)?.isAcceptableRemote == true else {
            log.error("dropped a remote ICE candidate with an address that can't be a peer")
            return
        }
        debugLog("\(role) remote candidate \(c.candidate)")
        let cand = RTCIceCandidate(sdp: c.candidate, sdpMLineIndex: mLine, sdpMid: c.sdpMid.isEmpty ? nil : c.sdpMid)
        queue.async {
            if self.hasRemoteDescription {
                self.pc?.add(cand) { err in if let err { self.log.error("addIceCandidate: \(err.localizedDescription, privacy: .public)") } }
            } else if self.pendingCandidates.count < ChannelLimits.maxPendingCandidates {
                self.pendingCandidates.append(cand)
            }
        }
    }

    public var isConnected: Bool { pc?.connectionState == .connected }

    public var channelsOpen: Bool {
        reliable?.readyState == .open
    }

    /// Bytes queued on the reliable channel and not yet handed to SCTP. Senders of bulk
    /// data (terminal output) stop producing while this is high.
    public var reliableBufferedAmount: UInt64 {
        reliable?.bufferedAmount ?? 0
    }

    /// Bytes queued on the files channel (file senders pace themselves on this).
    public var filesBufferedAmount: UInt64 {
        files?.bufferedAmount ?? 0
    }

    /// This side's current SDP (tests check what was negotiated).
    var localSDP: String? { pc?.localDescription?.sdp }

    /// True once the peer's files channel is open (a host that predates it closes it).
    public var filesChannelOpen: Bool {
        files?.readyState == .open
    }

    /// The remote description's SDP (nil before one is applied).
    var remoteSDP: String? { pc?.remoteDescription?.sdp }

    /// The DTLS certificate fingerprint an SDP declares (`a=fingerprint:` value, lowercased).
    /// A peer process keeps its certificate for the life of its connection, so a different
    /// fingerprint in a renegotiation means a different process answered.
    static func dtlsFingerprint(_ sdp: String) -> String? {
        for line in sdp.split(whereSeparator: \.isNewline) where line.hasPrefix("a=fingerprint:") {
            return line.dropFirst("a=fingerprint:".count).trimmingCharacters(in: .whitespaces).lowercased()
        }
        return nil
    }

    /// Serialized `message`, or nil if it can't go on a data channel: libwebrtc closes a
    /// channel handed a message over the negotiated max-message-size.
    static func wireBytes(_ message: FHChannelMessage) -> Data? {
        guard let data: Data = try? message.serializedBytes(), data.count <= ChannelLimits.maxMessageBytes else { return nil }
        return data
    }

    /// Sends a file-transfer message on the files channel.
    @discardableResult
    public func sendFile(_ message: FHChannelMessage) -> Bool {
        guard let data = Self.wireBytes(message), let ch = files, ch.readyState == .open else { return false }
        return ch.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    /// Sends a channel message. Pointer moves go on the unreliable channel.
    @discardableResult
    public func send(_ message: FHChannelMessage, reliable useReliable: Bool = true) -> Bool {
        guard let data = Self.wireBytes(message) else {
            log.error("dropped an oversized channel message")
            return false
        }
        let ch = useReliable ? reliable : (unreliable ?? reliable)
        guard let ch, ch.readyState == .open else { return false }
        // Drop unreliable traffic if the channel is backing up (moves are superseded anyway).
        if !useReliable && ch.bufferedAmount > 16 * 1024 { return false }
        return ch.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    public func close() {
        let pc = self.pc
        self.pc = nil
        unreliable?.close()
        reliable?.close()
        files?.close()
        pc?.close()
    }

    public func stats() async -> SessionStats {
        guard let pc else { return SessionStats() }
        let report: RTCStatisticsReport = await withCheckedContinuation { cont in
            pc.statistics { cont.resume(returning: $0) }
        }
        let raw = SessionStats(report: report)
        // libwebrtc's framesPerSecond overshoots after bursts, and its decode / jitter
        // averages are lifetime totals; the sampler reports the last interval instead.
        return sampler.withLock { sampler in
            var s = raw
            sampler.apply(to: &s)
            return s
        }
    }

    private let sampler = OSAllocatedUnfairLock(initialState: StatsSampler())

    // MARK: - helpers

    private func setRemote(_ sdp: RTCSessionDescription) async throws {
        guard let pc else { throw PeerSessionError.noPeerConnection }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(sdp) { err in if let err { cont.resume(throwing: err) } else { cont.resume() } }
        }
        queue.async {
            self.hasRemoteDescription = true
            let pending = self.pendingCandidates
            self.pendingCandidates.removeAll()
            for c in pending { pc.add(c) { _ in } }
        }
    }

    private func setLocal(_ sdp: RTCSessionDescription) async throws {
        guard let pc else { throw PeerSessionError.noPeerConnection }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(sdp) { err in if let err { cont.resume(throwing: err) } else { cont.resume() } }
        }
    }

    /// HEVC first when this device can use it (sharper text at the same bitrate), then
    /// H.264 High, then the rest. The answerer keeps the offer's order where it can, so
    /// a peer without HEVC simply ends up on H.264.
    private static func preferCodecs(_ transceiver: RTCRtpTransceiver, dropRTX: Bool) {
        let caps = WebRTCEngine.factory.rtpReceiverCapabilities(forKind: kRTCMediaStreamTrackKindVideo)
        let codecs = caps.codecs
        let hevc = HEVCSupport.enabled
        func rank(_ c: RTCRtpCodecCapability) -> Int {
            if c.name == HEVCSupport.codecName { return -1 }
            if c.name == kRTCVideoCodecH264Name {
                let p = c.parameters["profile-level-id"] ?? ""
                let pm = c.parameters["packetization-mode"] ?? "0"
                return (p.hasPrefix("64") ? 0 : 2) + (pm == "1" ? 0 : 1)
            }
            if ["rtx", "red", "ulpfec"].contains(c.name.lowercased()) { return 10 }
            return 20
        }
        // With HEVC off (setting, or no hardware) it is left out entirely, so the answer can't pick it.
        let sorted = codecs.filter { Self.keep($0.name, hevc: hevc, dropRTX: dropRTX) }.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        // setCodecPreferences:error: and its deprecated twin import to the same Swift name; call the new one by selector.
        typealias SetPrefs = @convention(c) (AnyObject, Selector, NSArray, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
        let sel = NSSelectorFromString("setCodecPreferences:error:")
        guard transceiver.responds(to: sel) else { return }
        let fn = unsafeBitCast(transceiver.method(for: sel), to: SetPrefs.self)
        var err: NSError?
        let ok = fn(transceiver, sel, sorted as NSArray, &err)
        debugLog("setCodecPreferences ok=\(ok) err=\(String(describing: err)) first=\(sorted.first.map { "\($0.name) \($0.parameters)" } ?? "-")")
    }

    /// Which codecs go into the preferences. HEVC only when enabled here.
    /// `dropRTX` (host answer to an offer with H.265, so the session will be HEVC) also
    /// leaves out RTX, RED, ULPFEC and FlexFEC: libwebrtc's H.265 receive path took RTX
    /// padding for losses and froze until the next keyframe (3 s stalls; a 12 s loopback
    /// had 2 of them with RTX and none without, 2026-11-28). NACK still works, with
    /// retransmissions on the video stream itself. H.264 sessions negotiate as before.
    static func keep(_ name: String, hevc: Bool, dropRTX: Bool) -> Bool {
        switch name.lowercased() {
        case HEVCSupport.codecName.lowercased(): hevc
        case "rtx", "red", "ulpfec", "flexfec-03": !dropRTX
        default: true
        }
    }

    private func checkChannelsOpen() {
        guard !channelsOpened, reliable?.readyState == .open else { return }
        channelsOpened = true
        delegate?.peerChannelsDidOpen(self)
    }
}

extension PeerSession: RTCPeerConnectionDelegate {
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    public func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        debugLog("\(role) ice state \(newState.rawValue)")
    }
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    public func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        debugLog("\(role) local candidate \(candidate.sdp)")
        var c = FHIceCandidate()
        c.candidate = candidate.sdp
        c.sdpMid = candidate.sdpMid ?? ""
        c.sdpMlineIndex = UInt32(max(0, candidate.sdpMLineIndex))
        queue.async { self.delegate?.peer(self, didGenerate: c) }
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        // Host side: channels created by the client. Only the expected labels,
        // and only the first of each, are accepted; anything else is closed without
        // ever becoming a message source (security review F-29).
        queue.async {
            guard self.acceptRemoteChannel(dataChannel) else {
                self.log.error("closed unexpected data channel")
                dataChannel.close()
                return
            }
            dataChannel.delegate = self
            self.checkChannelsOpen()
        }
    }

    /// Records `ch` as one of Farhand's two channels if it is a legitimate one (queue).
    func acceptRemoteChannel(_ ch: RTCDataChannel) -> Bool {
        guard role == .host else { return false }
        switch ch.label {
        case ChannelLabel.unreliable where unreliable == nil: unreliable = ch
        case ChannelLabel.reliable where reliable == nil: reliable = ch
        case ChannelLabel.files where files == nil: files = ch
        default: return false
        }
        return true
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        debugLog("\(role) connection state \(newState.rawValue)")
        let s: PeerLinkState
        switch newState {
        case .new: s = .new
        case .connecting: s = .connecting
        case .connected: s = .connected
        case .disconnected: s = .disconnected
        case .failed: s = .failed
        case .closed: s = .closed
        @unknown default: s = .failed
        }
        queue.async { self.delegate?.peer(self, didChange: s) }
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        debugLog("\(role) didAddReceiver track=\(String(describing: rtpReceiver.track?.kind))")
        if let track = rtpReceiver.track as? RTCVideoTrack {
            queue.async { self.delegate?.peer(self, didReceiveVideoTrack: track) }
        }
    }
}

extension PeerSession: RTCDataChannelDelegate {
    public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        queue.async {
            self.checkChannelsOpen()
            if dataChannel === self.reliable, self.channelsOpened, self.pc != nil, dataChannel.readyState == .closed {
                self.delegate?.peerReliableChannelDidClose(self)
            }
        }
    }

    public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard buffer.data.count <= ChannelLimits.maxMessageBytes,
              let msg = try? FHChannelMessage(serializedBytes: buffer.data) else { return }
        queue.async {
            // Only messages from our own channels count, and file data only on the files channel.
            if dataChannel === self.files {
                guard msg.isFileTransfer else { return }
            } else {
                guard dataChannel === self.reliable || dataChannel === self.unreliable, !msg.isFileTransfer else { return }
            }
            self.delegate?.peer(self, didReceive: msg)
        }
    }
}
