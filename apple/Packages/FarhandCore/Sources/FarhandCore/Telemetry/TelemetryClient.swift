import Foundation
import os

/// Where telemetry goes. `APIClient` is the real one; tests use a stub.
public protocol TelemetryTransport: Sendable {
    /// POST /api/v1/telemetry with a JSON batch body.
    func sendTelemetryBatch(_ body: Data) async throws -> TelemetryBatchResult
    /// PUT /api/v1/telemetry/preference {enabled}.
    func putTelemetryPreference(enabled: Bool) async throws
    /// POST /api/v1/telemetry/diagnostics with one diagnostic.
    func sendTelemetryDiagnostic(_ body: Data) async throws
}

public struct TelemetryBatchResult: Codable, Sendable, Equatable {
    public var accepted: Int
    public var rejected: Int

    public init(accepted: Int, rejected: Int) {
        self.accepted = accepted
        self.rejected = rejected
    }

    enum CodingKeys: String, CodingKey { case accepted, rejected }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accepted = try c.decodeIfPresent(Int.self, forKey: .accepted) ?? 0
        rejected = try c.decodeIfPresent(Int.self, forKey: .rejected) ?? 0
    }
}

/// The "Share usage data" switch (UserDefaults; on unless the user turned it off).
public enum TelemetryPreference {
    public static let enabledKey = "telemetry.enabled"
    /// Last value the server confirmed with 204; absent until the first PUT.
    public static let confirmedKey = "telemetry.confirmedEnabled"
    /// A telemetry_opt_out event still has to reach the server.
    public static let optOutPendingKey = "telemetry.optOutPending"

    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
}

/// Batch request body (events.json `endpoints.batch`).
struct TelemetryBatchBody: Encodable {
    var app: TelemetryAppInfo
    var events: [TelemetryEvent]
}

/// Queues allowlisted events on disk and sends them in batches. All work runs on the
/// actor, off the main thread; callers never wait on the network (use `Telemetry.record`).
///
/// - Queue: Application Support/Farhand/telemetry-queue.json, at most `maxQueued`
///   events (oldest dropped), events older than 7 days dropped.
/// - Sending: batches of at most 50 events and 64 KB, every `flushInterval` s, on
///   `flush()` (app background/terminate, session end); exponential backoff after a
///   failure, and a 429's Retry-After is honoured.
/// - Switch: off sends telemetry_opt_out, PUTs {enabled:false}, clears the queue and
///   stops collecting; on PUTs {enabled:true}.
public actor TelemetryClient {
    public struct Configuration: Sendable {
        public var queueURL: URL
        public var maxQueued = 1000
        public var maxAge: TimeInterval = TimeInterval(TelemetrySchema.maxEventAgeDays) * 86_400
        public var batchSize = TelemetrySchema.maxEventsPerBatch
        public var maxBodyBytes = TelemetrySchema.maxBodyBytes
        public var flushInterval: TimeInterval = 60
        public var minBackoff: TimeInterval = 30
        public var maxBackoff: TimeInterval = 3600

        public init(queueURL: URL = TelemetryClient.defaultQueueURL) {
            self.queueURL = queueURL
        }
    }

    public static var defaultQueueURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Farhand", isDirectory: true)
        return dir.appendingPathComponent("telemetry-queue.json")
    }

    public let config: Configuration
    private let baseApp: TelemetryAppInfo
    private let transport: TelemetryTransport
    private nonisolated(unsafe) let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private var queue: [TelemetryEvent] = []
    private var enabled: Bool
    private var flushing = false
    private var failures = 0
    private var notBefore = Date.distantPast
    private var loop: Task<Void, Never>?
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "telemetry")

    public init(app: TelemetryAppInfo, transport: TelemetryTransport, config: Configuration = Configuration(),
                defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = { Date() }) {
        self.baseApp = app
        self.transport = transport
        self.config = config
        self.defaults = defaults
        self.now = now
        self.enabled = TelemetryPreference.isEnabled(defaults)
        self.queue = Self.load(config.queueURL)
        if !enabled { queue = [] }
    }

    // MARK: public API

    public var isEnabled: Bool { enabled }
    public var queued: [TelemetryEvent] { queue }

    /// Starts the periodic flush and the launch-time preference sync.
    public func start() {
        guard loop == nil else { return }
        let interval = config.flushInterval
        loop = Task { [weak self] in
            await self?.syncPreferenceIfNeeded()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { break }
                await self?.flush()
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Queues an event; dropped while the switch is off or if it isn't allowlisted.
    public func record(_ event: TelemetryEvent) {
        guard enabled, event.name != .telemetryOptOut else { return }
        guard event.isValid else {
            log.error("dropped invalid telemetry event \(event.name.rawValue, privacy: .public)")
            assertionFailure("invalid telemetry event \(event)")
            return
        }
        queue.append(event)
        prune()
        persist()
    }

    /// Sends what's queued, unless a backoff is running. Never throws.
    public func flush() async {
        guard enabled, !flushing, now() >= notBefore else { return }
        flushing = true
        defer { flushing = false }
        prune()
        while enabled, !queue.isEmpty {
            let (batch, body) = nextBatch()
            guard !batch.isEmpty, let body else { break }
            do {
                let result = try await transport.sendTelemetryBatch(body)
                if result.rejected > 0 { log.error("server rejected \(result.rejected, privacy: .public) telemetry events") }
                remove(batch)
                failures = 0
                notBefore = .distantPast
            } catch let e as APIError where (400..<500).contains(e.status) && e.status != 429 && e.status != 401 {
                // The server will never take this batch (too big, malformed): drop it rather than retry forever.
                log.error("telemetry batch refused (\(e.status, privacy: .public)); dropping \(batch.count, privacy: .public) events")
                remove(batch)
            } catch {
                backoff(error)
                break
            }
        }
        persist()
    }

    /// The usage-data switch. Off: send telemetry_opt_out, tell the server, clear the queue.
    public func setEnabled(_ on: Bool) async {
        defaults.set(on, forKey: TelemetryPreference.enabledKey)
        enabled = on
        if on {
            defaults.set(false, forKey: TelemetryPreference.optOutPendingKey)
        } else {
            queue = []
            persist()
            defaults.set(true, forKey: TelemetryPreference.optOutPendingKey)
        }
        await syncPreferenceIfNeeded(force: true)
    }

    /// Brings the server in line with the switch if it differs from what the server
    /// last confirmed (launch, or after a failed attempt).
    public func syncPreferenceIfNeeded(force: Bool = false) async {
        let on = enabled
        if !on, defaults.bool(forKey: TelemetryPreference.optOutPendingKey) {
            let body = try? Self.encoder.encode(TelemetryBatchBody(app: app(), events: [.optOut(at: now())]))
            if let body, (try? await transport.sendTelemetryBatch(body)) != nil {
                defaults.set(false, forKey: TelemetryPreference.optOutPendingKey)
            }
        }
        let confirmed = defaults.object(forKey: TelemetryPreference.confirmedKey) as? Bool
        // The server treats a device it hasn't heard from as enabled.
        let needed = force || (on ? confirmed == false : confirmed != false)
        guard needed else { return }
        do {
            try await transport.putTelemetryPreference(enabled: on)
            // Only record it if the switch didn't flip meanwhile.
            if enabled == on { defaults.set(on, forKey: TelemetryPreference.confirmedKey) }
        } catch {
            log.error("telemetry preference not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// Sends one MetricKit diagnostic (not queued). Dropped while the switch is off.
    public func sendDiagnostic(_ d: TelemetryDiagnostic) async {
        guard enabled else { return }
        guard let body = try? Self.encoder.encode(d.body(app: app())) else { return }
        for attempt in 0..<3 {
            do {
                try await transport.sendTelemetryDiagnostic(body)
                return
            } catch let e as APIError where (400..<500).contains(e.status) && e.status != 429 && e.status != 401 {
                return
            } catch {
                let wait = (error as? APIError)?.retryAfter ?? Double(5 << attempt)
                try? await Task.sleep(nanoseconds: UInt64(min(wait, 120) * 1_000_000_000))
                guard enabled else { return }
            }
        }
    }

    // MARK: internals

    func app() -> TelemetryAppInfo {
        var a = baseApp
        a.installAgeDays = min(TelemetryInstall.installAgeDays(defaults: defaults, now: now()), 100_000)
        return a
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    /// The oldest events that fit in one request (count and byte limits).
    private func nextBatch() -> ([TelemetryEvent], Data?) {
        var count = min(config.batchSize, queue.count)
        let app = app()
        while count > 0 {
            let batch = Array(queue.prefix(count))
            guard let body = try? Self.encoder.encode(TelemetryBatchBody(app: app, events: batch)) else { return ([], nil) }
            if body.count <= config.maxBodyBytes { return (batch, body) }
            count = count / 2
        }
        return ([], nil)
    }

    private func remove(_ batch: [TelemetryEvent]) {
        var rest = queue
        for e in batch {
            if let i = rest.firstIndex(of: e) { rest.remove(at: i) }
        }
        queue = rest
    }

    private func backoff(_ error: Error) {
        failures += 1
        var wait = min(config.minBackoff * pow(2, Double(failures - 1)), config.maxBackoff)
        if let e = error as? APIError, e.status == 429, let r = e.retryAfter { wait = max(wait, r) }
        notBefore = now().addingTimeInterval(wait)
        log.info("telemetry send failed (\(String(describing: error), privacy: .public)); retry in \(Int(wait), privacy: .public) s")
    }

    /// Drops events older than the age limit, then the oldest beyond the cap.
    private func prune() {
        let cutoff = now().addingTimeInterval(-config.maxAge)
        queue.removeAll { $0.date < cutoff }
        if queue.count > config.maxQueued { queue.removeFirst(queue.count - config.maxQueued) }
    }

    private func persist() {
        let url = config.queueURL
        do {
            if queue.isEmpty {
                try? FileManager.default.removeItem(at: url)
                return
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.encoder.encode(queue).write(to: url, options: [.atomic])
        } catch {
            log.error("telemetry queue not saved: \(String(describing: error), privacy: .public)")
        }
    }

    private static func load(_ url: URL) -> [TelemetryEvent] {
        guard let data = try? Data(contentsOf: url),
              let events = try? JSONDecoder().decode([TelemetryEvent].self, from: data) else { return [] }
        return events.filter(\.isValid)
    }
}

// MARK: - Process-wide entry point

/// Fire-and-forget access to the app's TelemetryClient. Every call returns at once;
/// with no client configured (tests, previews) or the switch off, nothing happens.
public enum Telemetry {
    private static let box = OSAllocatedUnfairLock<TelemetryClient?>(initialState: nil)

    public static var client: TelemetryClient? { box.withLock { $0 } }

    public static func configure(_ client: TelemetryClient?) { box.withLock { $0 = client } }

    /// The switch as stored (readable from any thread, e.g. by a SwiftUI view).
    public static var isEnabled: Bool { TelemetryPreference.isEnabled() }

    public static func record(_ event: TelemetryEvent) {
        guard let c = client, isEnabled else { return }
        Task.detached(priority: .utility) { await c.record(event) }
    }

    public static func feature(_ f: TelemetryFeature) { record(.feature(f)) }
    public static func error(_ code: TelemetryErrorCode) { record(.error(code)) }

    /// One funnel step per install: later calls for the same step do nothing.
    public static func onboarding(_ step: OnboardingStep, defaults: UserDefaults = .standard) {
        let key = "telemetry.onboarding.\(step.rawValue)"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        record(.onboarding(step, secondsSinceFirstLaunch: TelemetryInstall.secondsSinceFirstLaunch(defaults: defaults)))
    }

    public static func hasRecordedOnboarding(_ step: OnboardingStep, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: "telemetry.onboarding.\(step.rawValue)")
    }

    /// Ask for a send now (session ended, app going to the background).
    public static func flushSoon() {
        guard let c = client else { return }
        Task.detached(priority: .utility) { await c.flush() }
    }

    /// Sends what's queued and returns when done or after `timeout` (app termination).
    public static func flush(timeout: TimeInterval) async {
        guard let c = client else { return }
        await withTaskGroup(of: Void.self) { g in
            g.addTask { await c.flush() }
            g.addTask { try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) }
            await g.next()
            g.cancelAll()
        }
    }

    public static func setEnabled(_ on: Bool) {
        TelemetryPreference.setStored(on)
        guard let c = client else { return }
        Task.detached(priority: .utility) { await c.setEnabled(on) }
    }

    public static func sendDiagnostic(_ d: TelemetryDiagnostic) {
        guard let c = client, isEnabled else { return }
        Task.detached(priority: .utility) { await c.sendDiagnostic(d) }
    }
}

extension TelemetryPreference {
    static func setStored(_ on: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: enabledKey)
    }
}
