import Foundation
@preconcurrency import WebRTC

/// Path + media numbers pulled from WebRTC stats, shown in the debug HUD and
/// used for the "Relayed" badge.
public struct SessionStats: Equatable, Sendable {
    public enum Path: String, Sendable { case unknown, direct, relayed }

    /// How the media gets there, finer than `path` (direct paths split by kind).
    /// Order of the fallback list: lan, ipv6, router/internet, relay.
    public enum Route: String, Sendable, CaseIterable {
        /// Same local network (both addresses private or link-local).
        case lan
        /// Direct over IPv6 across the internet.
        case ipv6
        /// Direct over IPv4 through the host's router port mapping (host side only:
        /// the client can't tell it from `internet`).
        case router
        /// Direct over IPv4 across the internet (NAT traversal or a mapped port).
        case internet
        /// Through the TURN relay.
        case relay
        case unknown

        /// The short label the session badge shows.
        public var label: String {
            switch self {
            case .lan: "Local network"
            case .ipv6: "Direct · IPv6"
            case .router, .internet: "Direct"
            case .relay: "Relayed"
            case .unknown: ""
            }
        }
    }

    public var path: Path = .unknown
    public var route: Route = .unknown
    /// Selected pair's addresses and local port (never sent anywhere; used for `route`
    /// and to spot the router-mapped port on the host).
    public var localAddress = ""
    public var localPort = 0
    public var remoteAddress = ""
    public var localCandidateType = ""
    public var remoteCandidateType = ""
    public var networkType = ""
    public var rttMs: Double?
    public var fps: Double?
    public var width: Int?
    public var height: Int?
    public var bytesReceived: Int64 = 0
    public var bytesSent: Int64 = 0
    public var framesDecoded: Int64 = 0
    public var framesDropped: Int64 = 0
    public var framesEncoded: Int64 = 0
    public var avgDecodeMs: Double?
    public var avgEncodeMs: Double?
    public var jitterBufferMs: Double?
    /// Lifetime counters from WebRTC (seconds / counts). `StatsSampler` turns them into
    /// per-interval averages; the lifetime averages above are only used for the first sample.
    public var totalDecodeTimeS: Double = 0
    public var totalEncodeTimeS: Double = 0
    public var jitterBufferDelayS: Double = 0
    public var jitterBufferEmitted: Double = 0
    public var qualityLimitation = ""
    /// Lifetime counters for session_video: packets (received side), freezes and keyframe
    /// requests (sent by the receiver, received by the sender).
    public var packetsLost: Int64 = 0
    public var packetsReceived: Int64 = 0
    public var freezeCount: Int64 = 0
    public var freezeS: Double = 0
    public var pliCount: Int64 = 0
    public var codec = ""
    public var timestamp = Date()

    public init() {}

    init(report: RTCStatisticsReport) {
        let stats = report.statistics
        func num(_ s: RTCStatistics, _ k: String) -> Double? { (s.values[k] as? NSNumber)?.doubleValue }
        func str(_ s: RTCStatistics, _ k: String) -> String? { s.values[k] as? String }

        // Selected candidate pair: via transport.selectedCandidatePairId, else nominated+succeeded.
        var pair: RTCStatistics?
        if let transport = stats.values.first(where: { $0.type == "transport" }),
           let pid = str(transport, "selectedCandidatePairId") {
            pair = stats[pid]
        }
        if pair == nil {
            pair = stats.values.first { $0.type == "candidate-pair" && str($0, "state") == "succeeded" && ($0.values["nominated"] as? NSNumber)?.boolValue == true }
        }
        if let pair {
            rttMs = num(pair, "currentRoundTripTime").map { $0 * 1000 }
            if let lid = str(pair, "localCandidateId"), let l = stats[lid] {
                localCandidateType = str(l, "candidateType") ?? ""
                networkType = str(l, "networkType") ?? ""
                localAddress = str(l, "address") ?? str(l, "ip") ?? ""
                localPort = Int(num(l, "port") ?? 0)
            }
            if let rid = str(pair, "remoteCandidateId"), let r = stats[rid] {
                remoteCandidateType = str(r, "candidateType") ?? ""
                remoteAddress = str(r, "address") ?? str(r, "ip") ?? ""
            }
            path = (localCandidateType == "relay" || remoteCandidateType == "relay") ? .relayed
                : (localCandidateType.isEmpty ? .unknown : .direct)
            route = Self.route(localType: localCandidateType, remoteType: remoteCandidateType,
                               local: localAddress, remote: remoteAddress)
        }

        for s in stats.values {
            let kind = str(s, "kind") ?? str(s, "mediaType")
            guard kind == "video" else { continue }
            if s.type == "inbound-rtp" {
                debugLog("inbound-rtp codecId=\(str(s, "codecId") ?? "-") decoder=\(str(s, "decoderImplementation") ?? "-") codecs=\(stats.values.filter { $0.type == "codec" }.map { "\($0.id)=\(str($0, "mimeType") ?? "")" })")
                fps = num(s, "framesPerSecond")
                width = num(s, "frameWidth").map(Int.init)
                height = num(s, "frameHeight").map(Int.init)
                bytesReceived = Int64(num(s, "bytesReceived") ?? 0)
                framesDecoded = Int64(num(s, "framesDecoded") ?? 0)
                framesDropped = Int64(num(s, "framesDropped") ?? 0)
                packetsLost = max(0, Int64(num(s, "packetsLost") ?? 0))
                packetsReceived = Int64(num(s, "packetsReceived") ?? 0)
                freezeCount = Int64(num(s, "freezeCount") ?? 0)
                freezeS = num(s, "totalFreezesDuration") ?? 0
                pliCount = Int64(num(s, "pliCount") ?? 0)
                if let t = num(s, "totalDecodeTime") {
                    totalDecodeTimeS = t
                    if framesDecoded > 0 { avgDecodeMs = t * 1000 / Double(framesDecoded) }
                }
                if let d = num(s, "jitterBufferDelay"), let n = num(s, "jitterBufferEmittedCount") {
                    jitterBufferDelayS = d; jitterBufferEmitted = n
                    if n > 0 { jitterBufferMs = d * 1000 / n }
                }
                if let cid = str(s, "codecId"), let c = stats[cid] { codec = str(c, "mimeType") ?? "" }
            } else if s.type == "outbound-rtp" {
                fps = num(s, "framesPerSecond")
                width = num(s, "frameWidth").map(Int.init)
                height = num(s, "frameHeight").map(Int.init)
                bytesSent = Int64(num(s, "bytesSent") ?? 0)
                let enc = num(s, "framesEncoded") ?? 0
                framesEncoded = Int64(enc)
                if let t = num(s, "totalEncodeTime") {
                    totalEncodeTimeS = t
                    if enc > 0 { avgEncodeMs = t * 1000 / enc }
                }
                qualityLimitation = str(s, "qualityLimitationReason") ?? ""
                pliCount = Int64(num(s, "pliCount") ?? 0)
                if let cid = str(s, "codecId"), let c = stats[cid] { codec = str(c, "mimeType") ?? "" }
            }
        }
    }

    static func route(localType: String, remoteType: String, local: String, remote: String) -> Route {
        if localType == "relay" || remoteType == "relay" { return .relay }
        guard !localType.isEmpty else { return .unknown }
        if IPAddressKind.isLocal(local) && IPAddressKind.isLocal(remote) { return .lan }
        if local.contains(":") || remote.contains(":") { return .ipv6 }
        return .internet
    }

    /// Estimated one-way video latency: half RTT + jitter buffer + decode (+ ~1 frame capture/encode/render).
    /// The frame term never uses less than 30 fps: on an idle screen ScreenCaptureKit only
    /// sends changed frames (fps reads ~5), but a new change still goes out at the capture
    /// cadence, so 1000/5 = 200 ms would overstate what a user feels.
    public var estimatedLatencyMs: Double? {
        guard let rtt = rttMs else { return nil }
        let frame = 1000.0 / max(fps ?? 60, 30)
        return rtt / 2 + (jitterBufferMs ?? 0) + (avgDecodeMs ?? 0) + frame
    }
}

/// Turns WebRTC's lifetime counters into numbers for the last interval. Lifetime averages
/// hide recovery: after one bad second (a network switch, say) the jitter-buffer average
/// stays high for the rest of the session. fps, decode, encode and jitter-buffer delay are
/// all computed from the change in counters since the previous sample.
public struct StatsSampler: Sendable {
    /// Samples closer together than this reuse the previous interval's numbers, so two
    /// callers polling at once don't produce a noisy 50 ms window.
    public static let minInterval: TimeInterval = 0.5

    struct Sample: Sendable {
        var at: Date
        var decoded: Int64, encoded: Int64
        var decodeS: Double, encodeS: Double
        var jbDelayS: Double, jbEmitted: Double
        init(_ s: SessionStats, at: Date) {
            self.at = at
            decoded = s.framesDecoded; encoded = s.framesEncoded
            decodeS = s.totalDecodeTimeS; encodeS = s.totalEncodeTimeS
            jbDelayS = s.jitterBufferDelayS; jbEmitted = s.jitterBufferEmitted
        }
        /// True when no counter went backwards (a new stream resets them).
        func follows(_ p: Sample) -> Bool {
            decoded >= p.decoded && encoded >= p.encoded && decodeS >= p.decodeS
                && encodeS >= p.encodeS && jbDelayS >= p.jbDelayS && jbEmitted >= p.jbEmitted
        }
    }

    private var last: Sample?
    private var fps: Double?, decodeMs: Double?, encodeMs: Double?, jitterMs: Double?

    public init() {}

    public mutating func apply(to s: inout SessionStats, now: Date = Date()) {
        let cur = Sample(s, at: now)
        guard let p = last, cur.follows(p) else {
            // First sample, or the counters were reset: lifetime averages are all we have.
            last = cur
            fps = s.fps; decodeMs = s.avgDecodeMs; encodeMs = s.avgEncodeMs; jitterMs = s.jitterBufferMs
            return
        }
        let dt = now.timeIntervalSince(p.at)
        if dt >= Self.minInterval {
            let frames = cur.decoded > 0 ? cur.decoded - p.decoded : cur.encoded - p.encoded
            fps = Double(frames) / dt
            // No new frames (idle screen): keep the last interval's figure rather than 0.
            if cur.decoded > p.decoded { decodeMs = (cur.decodeS - p.decodeS) * 1000 / Double(cur.decoded - p.decoded) }
            if cur.encoded > p.encoded { encodeMs = (cur.encodeS - p.encodeS) * 1000 / Double(cur.encoded - p.encoded) }
            if cur.jbEmitted > p.jbEmitted { jitterMs = (cur.jbDelayS - p.jbDelayS) * 1000 / (cur.jbEmitted - p.jbEmitted) }
            last = cur
        }
        if let fps { s.fps = fps }
        if decodeMs != nil { s.avgDecodeMs = decodeMs }
        if encodeMs != nil { s.avgEncodeMs = encodeMs }
        if jitterMs != nil { s.jitterBufferMs = jitterMs }
    }
}
