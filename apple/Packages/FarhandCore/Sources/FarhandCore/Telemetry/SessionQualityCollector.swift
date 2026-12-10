import Foundation
import Network
import os

/// Collects one session's stats samples (the same `SessionStats` the HUD and
/// metrics.jsonl use) and turns them into a session_quality summary with p50/p95.
/// Not thread-safe: the owner feeds it on its own queue.
public struct SessionQualityCollector: Sendable {
    public let startedAt: Date
    private var summary: SessionQualitySummary
    private var rtt: [Double] = []
    private var fps: [Double] = []
    private var decode: [Double] = []
    private var last: SessionStats?
    /// Bytes counted while the selected path was relayed (TURN).
    private var relayed: Int64 = 0
    /// Cap so a week-long session can't grow without bound (one sample a second).
    static let maxSamples = 4000

    // session_video (screen sessions)
    private var video: SessionVideoSummary
    private var view: SessionViewNote?
    private var unused: [Double] = []
    private var jitter: [Double] = []
    private var encode: [Double] = []
    private var limitSamples = 0
    private var limitCounts: [TelemetryLimitation: Int] = [:]
    private var lost: Int64 = 0, received: Int64 = 0

    public init(role: TelemetryRole, peerPlatform: TelemetryPeerPlatform, kind: TelemetrySessionKind,
                network: TelemetryNetwork = .unknown, startedAt: Date = Date(), calendar: Calendar = .current) {
        self.startedAt = startedAt
        summary = SessionQualitySummary(role: role, peerPlatform: peerPlatform, kind: kind)
        video = SessionVideoSummary(role: role)
        summary.network = network
        summary.localHour = calendar.component(.hour, from: startedAt)
    }

    public var network: TelemetryNetwork {
        get { summary.network }
        set { summary.network = newValue }
    }

    public var sampleCount: Int { rtt.count + fps.count }

    /// The viewer's screen changed (size, rotation, fold) or what it asked the display for.
    public mutating func note(view v: SessionViewNote) {
        guard v.widthPt > 0, v.heightPt > 0 else { return }
        if let old = view, abs(old.widthPt - v.widthPt) > 1 || abs(old.heightPt - v.heightPt) > 1 {
            video.viewChanges += 1
        }
        view = v
    }

    public mutating func add(_ s: SessionStats) {
        if summary.kind == .screen { addVideo(s) }
        if let v = s.rttMs, v.isFinite, v >= 0 { Self.append(&rtt, v) }
        if summary.kind == .screen {
            if let v = s.fps, v.isFinite, v >= 0 { Self.append(&fps, v) }
            if let v = s.avgDecodeMs, v.isFinite, v >= 0 { Self.append(&decode, v) }
        }
        if let prev = last, s.path == .relayed {
            // Counters reset with a new stream; only count forward progress.
            relayed += max(0, s.bytesReceived - prev.bytesReceived) + max(0, s.bytesSent - prev.bytesSent)
        } else if last == nil, s.path == .relayed {
            relayed += s.bytesReceived + s.bytesSent
        }
        last = s
    }

    private mutating func addVideo(_ s: SessionStats) {
        if let v = s.jitterBufferMs, v.isFinite, v >= 0, s.framesDecoded > 0 { Self.append(&jitter, v) }
        if let v = s.avgEncodeMs, v.isFinite, v >= 0, s.framesEncoded > 0 { Self.append(&encode, v) }
        if s.framesEncoded > 0 {
            let l = TelemetryLimitation(webRTC: s.qualityLimitation)
            if l != .unknown { limitSamples += 1; limitCounts[l, default: 0] += 1 }
        }
        if let w = s.width, let h = s.height, w > 0, h > 0 {
            if let p = last, let pw = p.width, let ph = p.height, pw > 0, ph > 0, (pw, ph) != (w, h) {
                video.resolutionChanges += 1
            }
            if let v = view { Self.append(&unused, Self.unusedPct(viewW: v.widthPt, viewH: v.heightPt, streamW: Double(w), streamH: Double(h))) }
        }
        // Lifetime counters restart with a new stream (frame or packet counts go back):
        // then the new values are all new; otherwise only forward progress counts.
        let p = last
        let restarted = p.map { s.framesDecoded < $0.framesDecoded || s.framesEncoded < $0.framesEncoded
            || s.packetsReceived < $0.packetsReceived } ?? true
        func step<T: Comparable & AdditiveArithmetic>(_ cur: T, _ prev: T?) -> T {
            guard let prev, !restarted else { return cur }
            return cur >= prev ? cur - prev : .zero
        }
        lost += step(s.packetsLost, p?.packetsLost)
        received += step(s.packetsReceived, p?.packetsReceived)
        video.freezes += step(s.freezeCount, p?.freezeCount)
        video.freezeS += step(s.freezeS, p?.freezeS)
        video.pli += step(s.pliCount, p?.pliCount)
    }

    /// Share of a view the whole picture leaves empty when fitted inside it (black bars), 0–100.
    public static func unusedPct(viewW: Double, viewH: Double, streamW: Double, streamH: Double) -> Double {
        guard viewW > 0, viewH > 0, streamW > 0, streamH > 0 else { return 0 }
        let va = viewW / viewH, sa = streamW / streamH
        return (1 - min(va, sa) / max(va, sa)) * 100
    }

    /// session_video for a screen session; nil for terminals or with no samples at all.
    public func videoSummary() -> SessionVideoSummary? {
        guard summary.kind == .screen, last != nil || view != nil else { return nil }
        var v = video
        if let n = view {
            v.resolution = n.resolution
            v.viewWidthPt = n.widthPt.rounded()
            v.viewHeightPt = n.heightPt.rounded()
            v.viewScale = n.scale
            if n.displayWidthPx > 0, n.displayHeightPx > 0 { v.displayWidthPx = n.displayWidthPx; v.displayHeightPx = n.displayHeightPx }
        }
        v.unusedViewPct = Self.percentile(unused, 0.5)
        v.fpsP5 = Self.percentile(fps, 0.05)
        if lost + received > 0 { v.lossPct = Double(lost) * 100 / Double(lost + received) }
        v.jitterMsP50 = Self.percentile(jitter, 0.5)
        v.encodeMsP50 = Self.percentile(encode, 0.5)
        if limitSamples > 0 {
            let held = limitCounts.filter { $0.key != .none }
            v.limitedPct = Double(held.values.reduce(0, +)) * 100 / Double(limitSamples)
            v.limitation = held.max { $0.value < $1.value || ($0.value == $1.value && $0.key.rawValue > $1.key.rawValue) }?.key ?? TelemetryLimitation.none
        }
        return v
    }

    /// The session's events: session_quality, plus session_video for a screen session.
    public func events(endReason: TelemetryEndReason, firstFrameMs: Double? = nil, now: Date = Date()) -> [TelemetryEvent] {
        var out = [event(endReason: endReason, firstFrameMs: firstFrameMs, now: now)]
        if let v = videoSummary() { out.append(.sessionVideo(v, at: now)) }
        return out
    }

    private static func append(_ a: inout [Double], _ v: Double) {
        if a.count >= maxSamples { a.removeFirst(a.count - maxSamples + 1) }
        a.append(v)
    }

    public func summary(endReason: TelemetryEndReason, firstFrameMs: Double? = nil, now: Date = Date()) -> SessionQualitySummary {
        var q = summary
        q.endReason = endReason
        q.firstFrameMs = firstFrameMs
        q.durationS = max(0, now.timeIntervalSince(startedAt))
        q.rttP50Ms = Self.percentile(rtt, 0.5)
        q.rttP95Ms = Self.percentile(rtt, 0.95)
        q.fpsP50 = Self.percentile(fps, 0.5)
        q.decodeMsP50 = Self.percentile(decode, 0.5)
        if let s = last {
            q.path = TelemetryPath(s.path)
            q.route = TelemetryRoute(s.route)
            q.localType = s.localCandidateType.isEmpty ? .unknown : TelemetryCandidateType(webRTC: s.localCandidateType)
            q.remoteType = s.remoteCandidateType.isEmpty ? .unknown : TelemetryCandidateType(webRTC: s.remoteCandidateType)
            q.codec = summary.kind == .terminal ? .none : TelemetryCodec(mimeType: s.codec)
            if summary.kind == .screen {
                q.width = s.width
                q.height = s.height
            }
            q.bytesIn = max(0, s.bytesReceived)
            q.bytesOut = max(0, s.bytesSent)
        }
        q.relayedBytes = relayed
        return q
    }

    public func event(endReason: TelemetryEndReason, firstFrameMs: Double? = nil, now: Date = Date()) -> TelemetryEvent {
        .sessionQuality(summary(endReason: endReason, firstFrameMs: firstFrameMs, now: now), at: now)
    }

    /// Nearest-rank percentile; nil without samples.
    public static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((p * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }
}

// MARK: - Network type

extension TelemetrySwitchNetwork {
    /// The interface a path uses; `.none` when it isn't usable.
    public init(path: NWPath) {
        guard path.status == .satisfied else { self = .none; return }
        if path.usesInterfaceType(.wifi) { self = .wifi }
        else if path.usesInterfaceType(.cellular) { self = .cellular }
        else if path.usesInterfaceType(.wiredEthernet) { self = .wired }
        else if path.usesInterfaceType(.other) || path.usesInterfaceType(.loopback) { self = .other }
        else { self = .unknown }
    }
}

/// Process-wide NWPathMonitor for the current network type (host sessions, which
/// don't run their own monitor). Starts on first use.
public final class NetworkTypeMonitor: @unchecked Sendable {
    public static let shared = NetworkTypeMonitor()
    private let monitor = NWPathMonitor()
    private let state = OSAllocatedUnfairLock(initialState: TelemetrySwitchNetwork.unknown)

    private init() {
        monitor.pathUpdateHandler = { [state] path in
            let t = TelemetrySwitchNetwork(path: path)
            state.withLock { $0 = t }
        }
        monitor.start(queue: DispatchQueue(label: "farhand.telemetry.network", qos: .utility))
    }

    public var current: TelemetrySwitchNetwork { state.withLock { $0 } }
}
