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

    public init(role: TelemetryRole, peerPlatform: TelemetryPeerPlatform, kind: TelemetrySessionKind,
                network: TelemetryNetwork = .unknown, startedAt: Date = Date(), calendar: Calendar = .current) {
        self.startedAt = startedAt
        summary = SessionQualitySummary(role: role, peerPlatform: peerPlatform, kind: kind)
        summary.network = network
        summary.localHour = calendar.component(.hour, from: startedAt)
    }

    public var network: TelemetryNetwork {
        get { summary.network }
        set { summary.network = newValue }
    }

    public var sampleCount: Int { rtt.count + fps.count }

    public mutating func add(_ s: SessionStats) {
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
