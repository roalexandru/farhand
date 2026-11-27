import Foundation
@preconcurrency import WebRTC

/// Path + media numbers pulled from WebRTC stats, shown in the debug HUD and
/// used for the "Relayed" badge.
public struct SessionStats: Equatable, Sendable {
    public enum Path: String, Sendable { case unknown, direct, relayed }

    public var path: Path = .unknown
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
    public var qualityLimitation = ""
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
            }
            if let rid = str(pair, "remoteCandidateId"), let r = stats[rid] {
                remoteCandidateType = str(r, "candidateType") ?? ""
            }
            path = (localCandidateType == "relay" || remoteCandidateType == "relay") ? .relayed
                : (localCandidateType.isEmpty ? .unknown : .direct)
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
                if let t = num(s, "totalDecodeTime"), framesDecoded > 0 { avgDecodeMs = t * 1000 / Double(framesDecoded) }
                if let d = num(s, "jitterBufferDelay"), let n = num(s, "jitterBufferEmittedCount"), n > 0 { jitterBufferMs = d * 1000 / n }
                if let cid = str(s, "codecId"), let c = stats[cid] { codec = str(c, "mimeType") ?? "" }
            } else if s.type == "outbound-rtp" {
                fps = num(s, "framesPerSecond")
                width = num(s, "frameWidth").map(Int.init)
                height = num(s, "frameHeight").map(Int.init)
                bytesSent = Int64(num(s, "bytesSent") ?? 0)
                let enc = num(s, "framesEncoded") ?? 0
                framesEncoded = Int64(enc)
                if let t = num(s, "totalEncodeTime"), enc > 0 { avgEncodeMs = t * 1000 / enc }
                qualityLimitation = str(s, "qualityLimitationReason") ?? ""
                if let cid = str(s, "codecId"), let c = stats[cid] { codec = str(c, "mimeType") ?? "" }
            }
        }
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
