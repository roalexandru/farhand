import FarhandCore
import Foundation

/// Appends one JSON line per session event (first frame, recovery, periodic stats, end)
/// to Application Support/Farhand/metrics.jsonl. It stays on the device. It lets the
/// acceptance checks be read off a real phone (`devicectl device copy from`) without
/// anyone reading numbers off the HUD. Capped at 512 KB; the oldest half is dropped.
public enum SessionMetricsLog {
    public static var url: URL = {
        FarhandPaths.supportDirectory.appendingPathComponent("metrics.jsonl")
    }()
    static let maxBytes = 512 * 1024
    private static let queue = DispatchQueue(label: "farhand.metrics")

    /// The Mac's name never goes in the log, only its device ID (`host_id`; security
    /// review F-34): a "host" field is dropped here whoever passes it.
    public static func record(_ event: String, _ fields: [String: Any]) {
        var obj = fields
        obj["host"] = nil
        obj["event"] = event
        obj["t"] = ISO8601DateFormatter.metrics.string(from: Date())
        guard JSONSerialization.isValidJSONObject(obj),
              var line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        queue.async { append(line) }
    }

    /// Waits for pending writes (tests).
    static func flush() { queue.sync {} }

    private static func append(_ line: Data) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? Int, size + line.count > maxBytes,
           let old = try? Data(contentsOf: url) {
            // Keep the newer half, starting on a line boundary.
            let tail = old.suffix(from: old.startIndex + old.count / 2)
            let start = tail.firstIndex(of: 0x0A).map { $0 + 1 } ?? tail.endIndex
            try? Data(old[start...]).write(to: url, options: .atomic)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
            try? h.close()
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }

    /// `message` with the Mac's name taken out (failure texts often quote it).
    static func withoutName(_ message: String, of hostName: String) -> String {
        hostName.isEmpty ? message : message.replacingOccurrences(of: hostName, with: "the Mac")
    }

    static func fields(_ s: SessionStats) -> [String: Any] {
        var f: [String: Any] = [
            "path": "\(s.path)", "route": s.route.rawValue, "local": s.localCandidateType, "remote": s.remoteCandidateType,
            "net": s.networkType, "codec": s.codec, "dropped": s.framesDropped,
        ]
        if let v = s.fps { f["fps"] = (v * 10).rounded() / 10 }
        if let w = s.width, let h = s.height { f["size"] = "\(w)x\(h)" }
        if let v = s.rttMs { f["rtt_ms"] = (v * 10).rounded() / 10 }
        if let v = s.estimatedLatencyMs { f["est_latency_ms"] = v.rounded() }
        if let v = s.avgDecodeMs { f["decode_ms"] = (v * 10).rounded() / 10 }
        return f
    }
}

extension ISO8601DateFormatter {
    static let metrics: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
