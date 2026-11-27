import Foundation
import MetricKit

/// One MetricKit diagnostic for POST /api/v1/telemetry/diagnostics (events.json
/// `diagnostics`). Strings are length-capped and nothing under /Users is kept.
public struct TelemetryDiagnostic: Sendable, Equatable {
    public var kind: TelemetryDiagnosticKind
    public var exceptionType: String?
    public var exceptionCode: String?
    public var signal: String?
    public var terminationReason: String?
    public var frames: String?

    public init(kind: TelemetryDiagnosticKind, exceptionType: String? = nil, exceptionCode: String? = nil,
                signal: String? = nil, terminationReason: String? = nil, frames: String? = nil) {
        self.kind = kind
        self.exceptionType = Self.clean(exceptionType, max: 64)
        self.exceptionCode = Self.clean(exceptionCode, max: 64)
        self.signal = Self.clean(signal, max: 32)
        self.terminationReason = Self.clean(terminationReason, max: 256)
        self.frames = frames.flatMap { Self.clean($0, max: TelemetrySchema.maxFramesChars) }
    }

    struct Body: Encodable {
        var app: TelemetryAppInfo
        var kind: TelemetryDiagnosticKind
        var exception_type: String?
        var exception_code: String?
        var signal: String?
        var termination_reason: String?
        var frames: String?
    }

    func body(app: TelemetryAppInfo) -> Body {
        Body(app: app, kind: kind, exception_type: exceptionType, exception_code: exceptionCode, signal: signal,
             termination_reason: terminationReason, frames: frames)
    }

    /// Nil for empty values or anything that mentions a home folder path; else truncated.
    static func clean(_ s: String?, max: Int) -> String? {
        guard let s, !s.isEmpty, !s.contains("/Users/") else { return nil }
        return s.count <= max ? s : String(s.prefix(max))
    }

    // MARK: call stacks

    /// Compact text for a MetricKit call stack tree (`MXCallStackTree.jsonRepresentation()`):
    /// one line per frame, "binary +offset" (or "binary symbol" if MetricKit gave one),
    /// the attributed thread first. Lines that mention /Users/ are dropped; the result
    /// stays within `maxChars` and ends on a whole line.
    public static func frames(fromCallStackJSON data: Data, maxChars: Int = TelemetrySchema.maxFramesChars,
                              maxFramesPerThread: Int = 40) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stacks = root["callStacks"] as? [[String: Any]] else { return nil }
        let ordered = stacks.filter { ($0["threadAttributed"] as? Bool) == true }
            + stacks.filter { ($0["threadAttributed"] as? Bool) != true }
        var lines: [String] = []
        for (i, stack) in ordered.enumerated() {
            var frames: [String] = []
            var queue = stack["callStackRootFrames"] as? [[String: Any]] ?? []
            // Root frames are the top of the stack; each frame's subFrames are its callers.
            while let f = queue.first, frames.count < maxFramesPerThread {
                queue.removeFirst()
                if let line = frameLine(f) { frames.append(line) }
                if let sub = f["subFrames"] as? [[String: Any]] { queue.insert(contentsOf: sub, at: 0) }
            }
            guard !frames.isEmpty else { continue }
            lines.append(i == 0 && (stack["threadAttributed"] as? Bool) == true ? "thread (crashed/attributed)" : "thread \(i)")
            lines.append(contentsOf: frames)
        }
        var out = ""
        for line in lines {
            let next = out.isEmpty ? line : out + "\n" + line
            if next.count > maxChars { break }
            out = next
        }
        return out.isEmpty ? nil : out
    }

    static func frameLine(_ f: [String: Any]) -> String? {
        let rawName = f["binaryName"] as? String ?? "?"
        // A binary name is a file name; keep only the last path component just in case.
        let name = rawName.split(separator: "/").last.map(String.init) ?? rawName
        let line: String
        if let symbol = f["symbol"] as? String ?? f["symbolName"] as? String, !symbol.isEmpty {
            line = "\(name) \(symbol)"
        } else if let off = (f["offsetIntoBinaryTextSegment"] as? NSNumber)?.uint64Value {
            line = "\(name) +0x\(String(off, radix: 16))"
        } else if let addr = (f["address"] as? NSNumber)?.uint64Value {
            line = "\(name) 0x\(String(addr, radix: 16))"
        } else {
            line = name
        }
        guard !line.contains("/Users/") else { return nil }
        return String(line.prefix(200))
    }
}

/// Forwards MetricKit diagnostics (crash, hang, CPU and disk-write exceptions) to the
/// Worker, while the usage-data switch is on. Keep one alive for the app's lifetime.
public final class TelemetryDiagnosticsSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    public override init() {
        super.init()
        MXMetricManager.shared.add(self)
    }

    deinit { MXMetricManager.shared.remove(self) }

    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard Telemetry.isEnabled else { return }
        for d in payloads.flatMap(Self.diagnostics) { Telemetry.sendDiagnostic(d) }
    }

    static func diagnostics(_ p: MXDiagnosticPayload) -> [TelemetryDiagnostic] {
        var out: [TelemetryDiagnostic] = []
        for c in p.crashDiagnostics ?? [] {
            out.append(TelemetryDiagnostic(kind: .crash, exceptionType: c.exceptionType?.stringValue,
                                           exceptionCode: c.exceptionCode?.stringValue, signal: c.signal?.stringValue,
                                           terminationReason: c.terminationReason, frames: frames(c.callStackTree)))
        }
        for h in p.hangDiagnostics ?? [] {
            out.append(TelemetryDiagnostic(kind: .hang, frames: frames(h.callStackTree)))
        }
        for c in p.cpuExceptionDiagnostics ?? [] {
            out.append(TelemetryDiagnostic(kind: .cpuException, frames: frames(c.callStackTree)))
        }
        for d in p.diskWriteExceptionDiagnostics ?? [] {
            out.append(TelemetryDiagnostic(kind: .diskWriteException, frames: frames(d.callStackTree)))
        }
        #if os(iOS)
        if #available(iOS 16.0, *) {
            for l in p.appLaunchDiagnostics ?? [] {
                out.append(TelemetryDiagnostic(kind: .appLaunch, frames: frames(l.callStackTree)))
            }
        }
        #endif
        return out
    }

    private static func frames(_ tree: MXCallStackTree) -> String? {
        TelemetryDiagnostic.frames(fromCallStackJSON: tree.jsonRepresentation())
    }
}
