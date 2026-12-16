import Foundation
import XCTest
@testable import FarhandCore

/// Records what TelemetryClient sends; no network.
final class StubTelemetryTransport: TelemetryTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _batches: [Data] = []
    private var _preferences: [Bool] = []
    private var _diagnostics: [Data] = []
    /// Errors thrown by the next batch sends, in order.
    var batchErrors: [Error] = []

    var batches: [Data] { lock.withLock { _batches } }
    var preferences: [Bool] { lock.withLock { _preferences } }
    var diagnostics: [Data] { lock.withLock { _diagnostics } }

    func sendTelemetryBatch(_ body: Data) async throws -> TelemetryBatchResult {
        try lock.withLock {
            if !batchErrors.isEmpty { throw batchErrors.removeFirst() }
            _batches.append(body)
        }
        return TelemetryBatchResult(accepted: 1, rejected: 0)
    }

    func putTelemetryPreference(enabled: Bool) async throws {
        lock.withLock { _preferences.append(enabled) }
    }

    func sendTelemetryDiagnostic(_ body: Data) async throws {
        lock.withLock { _diagnostics.append(body) }
    }

    /// Decoded batch bodies.
    func batchJSON() -> [[String: Any]] {
        batches.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    func batchEventNames() -> [[String]] {
        batchJSON().map { ($0["events"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date = Date()) { self.t = t }
    var now: Date { lock.withLock { t } }
    func advance(_ s: TimeInterval) { lock.withLock { t = t.addingTimeInterval(s) } }
}

final class TelemetryTests: XCTestCase {
    var dir: URL!
    var defaults: UserDefaults!
    var suite: String!
    let app = TelemetryAppInfo(platform: .mac, version: "0.1.0", build: 42, os: "27.3.0")

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("telemetry-\(UUID().uuidString)")
        suite = "telemetry-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        defaults.removePersistentDomain(forName: suite)
    }

    func makeClient(_ transport: StubTelemetryTransport, clock: TestClock = TestClock(),
                    configure: (inout TelemetryClient.Configuration) -> Void = { _ in }) -> TelemetryClient {
        var config = TelemetryClient.Configuration(queueURL: dir.appendingPathComponent("telemetry-queue.json"))
        configure(&config)
        return TelemetryClient(app: app, transport: transport, config: config, defaults: defaults, now: { clock.now })
    }

    // MARK: schema

    /// The Swift enums and field lists must match protocol/telemetry/events.json exactly, both ways.
    func testSchemaMatchesEventsJSON() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("protocol/telemetry/events.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let events = try XCTUnwrap(json["events"] as? [String: [String: Any]])

        XCTAssertEqual(Set(events.keys), Set(TelemetryEventName.allCases.map(\.rawValue)), "event names")
        for name in TelemetryEventName.allCases {
            let file = try XCTUnwrap(events[name.rawValue])
            let swift = try XCTUnwrap(TelemetrySchema.events[name], "no Swift schema for \(name.rawValue)")
            let fileStrings = try XCTUnwrap(file["strings"] as? [String: [String]])
            XCTAssertEqual(Set(fileStrings.keys), Set(swift.strings.keys), "\(name.rawValue) string fields")
            for (field, values) in fileStrings {
                XCTAssertEqual(values, swift.strings[field], "\(name.rawValue).\(field) values")
            }
            let fileNumbers = try XCTUnwrap(file["numbers"] as? [String: [Double]])
            XCTAssertEqual(Set(fileNumbers.keys), Set(swift.numbers.keys), "\(name.rawValue) number fields")
            for (field, range) in fileNumbers {
                XCTAssertEqual(range.count, 2)
                XCTAssertEqual(range.first, swift.numbers[field]?.lowerBound, "\(name.rawValue).\(field) min")
                XCTAssertEqual(range.last, swift.numbers[field]?.upperBound, "\(name.rawValue).\(field) max")
            }
        }

        let appFields = try XCTUnwrap(json["app_fields"] as? [String: [String: Any]])
        XCTAssertEqual(Set(appFields.keys), ["platform", "version", "build", "os", "install_age_days"])
        XCTAssertEqual(appFields["platform"]?["enum"] as? [String], TelemetrySchema.platforms)
        let encodedApp = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(app)) as? [String: Any])
        XCTAssertEqual(Set(encodedApp.keys), Set(appFields.keys), "app object keys")

        let limits = try XCTUnwrap(json["limits"] as? [String: Int])
        XCTAssertEqual(limits["max_events_per_batch"], TelemetrySchema.maxEventsPerBatch)
        XCTAssertEqual(limits["max_body_bytes"], TelemetrySchema.maxBodyBytes)
        XCTAssertEqual(limits["max_event_age_days"], TelemetrySchema.maxEventAgeDays)
        XCTAssertEqual(limits["max_string_chars"], TelemetrySchema.maxStringChars)

        let diag = try XCTUnwrap(json["diagnostics"] as? [String: Any])
        XCTAssertEqual(diag["kind"] as? [String], TelemetrySchema.diagnosticKinds)
        XCTAssertEqual(diag["max_frames_chars"] as? Int, TelemetrySchema.maxFramesChars)
        let diagFields = try XCTUnwrap(diag["fields"] as? [String: String])
        let body = TelemetryDiagnostic(kind: .crash, exceptionType: "1", exceptionCode: "2", signal: "11",
                                       terminationReason: "r", frames: "f").body(app: app)
        let encodedDiag = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        XCTAssertEqual(Set(encodedDiag.keys), Set(diagFields.keys).union(["app", "kind"]), "diagnostic body keys")
    }

    func testTypedConstructorsProduceValidEvents() {
        var q = SessionQualityCollector(role: .client, peerPlatform: .mac, kind: .screen, network: .wifi)
        var st = SessionStats()
        st.rttMs = 20; st.fps = 60; st.avgDecodeMs = 3; st.width = 1920; st.height = 1080
        st.codec = "video/H264"; st.localCandidateType = "host"; st.remoteCandidateType = "srflx"; st.path = .direct
        q.add(st)
        let events: [TelemetryEvent] = [
            .appLaunch(firstLaunch: true),
            .onboarding(.paired, secondsSinceFirstLaunch: 99_999_999),   // clamped
            .networkSwitch(from: .wifi, to: .cellular, recoveryMs: 1200),
            .feature(.zoomUsed), .error(.iceFailed), .optOut(),
            q.event(endReason: .user, firstFrameMs: 450),
        ]
        for e in events { XCTAssertTrue(e.isValid, "\(e)") }
        XCTAssertEqual(events[1].n["seconds_since_first_launch"], 31_536_000)
        XCTAssertFalse(TelemetryEvent(.feature, s: ["name": "free text"]).isValid)
        XCTAssertFalse(TelemetryEvent(.feature, s: ["window_title": "x"]).isValid)
    }

    // MARK: queue

    func testQueuePersistsAcrossInstances() async {
        let t = StubTelemetryTransport()
        let a = makeClient(t)
        await a.record(.feature(.fullscreen))
        await a.record(.error(.decodeFailed))
        let b = makeClient(t)
        let names = await b.queued.map(\.name)
        XCTAssertEqual(names, [.feature, .error])
        XCTAssertTrue(t.batches.isEmpty)
    }

    func testFlushSplitsIntoBatchesOf50() async {
        let t = StubTelemetryTransport()
        let c = makeClient(t)
        for _ in 0..<120 { await c.record(.feature(.keyboardOpened)) }
        await c.flush()
        XCTAssertEqual(t.batchEventNames().map(\.count), [50, 50, 20])
        let left = await c.queued.count
        XCTAssertEqual(left, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("telemetry-queue.json").path))
    }

    func testEventsOlderThanSevenDaysAreDropped() async {
        let t = StubTelemetryTransport()
        let clock = TestClock()
        let c = makeClient(t, clock: clock)
        await c.record(.feature(.fullscreen, at: clock.now))
        clock.advance(6 * 86_400)
        await c.record(.feature(.checkUpdates, at: clock.now))
        clock.advance(1.5 * 86_400)   // the first is now 7.5 days old
        let reopened = makeClient(t, clock: clock)
        await reopened.flush()
        let sent = t.batchJSON().flatMap { $0["events"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual((sent.first?["s"] as? [String: String])?["name"], "check_updates")
    }

    func testQueueIsCapped() async {
        let t = StubTelemetryTransport()
        let c = makeClient(t) { $0.maxQueued = 1000 }
        for i in 0..<1005 { await c.record(.feature(.clipboardSync, count: i + 1)) }
        let q = await c.queued
        XCTAssertEqual(q.count, 1000)
        XCTAssertEqual(q.first?.n["count"], 6, "the oldest five were dropped")
    }

    // MARK: switch

    func testOptOutStopsCollectionAndClearsQueue() async {
        let t = StubTelemetryTransport()
        let c = makeClient(t)
        await c.record(.feature(.fullscreen))
        await c.setEnabled(false)
        XCTAssertEqual(t.batchEventNames(), [["telemetry_opt_out"]], "only the opt-out is sent")
        XCTAssertEqual(t.preferences, [false])
        var q = await c.queued
        XCTAssertTrue(q.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("telemetry-queue.json").path))
        await c.record(.feature(.zoomUsed))
        await c.flush()
        q = await c.queued
        XCTAssertTrue(q.isEmpty)
        XCTAssertEqual(t.batches.count, 1)
        XCTAssertFalse(TelemetryPreference.isEnabled(defaults))
        XCTAssertEqual(defaults.object(forKey: TelemetryPreference.confirmedKey) as? Bool, false)

        // A new instance (next launch) stays off and doesn't resend anything.
        let next = makeClient(t)
        await next.syncPreferenceIfNeeded()
        XCTAssertEqual(t.preferences, [false])
        XCTAssertEqual(t.batches.count, 1)

        await next.setEnabled(true)
        XCTAssertEqual(t.preferences, [false, true])
        await next.record(.feature(.zoomUsed))
        let count = await next.queued.count
        XCTAssertEqual(count, 1)
    }

    func testOptOutRetriedAtLaunchWhenOffline() async {
        let t = StubTelemetryTransport()
        t.batchErrors = [URLError(.notConnectedToInternet)]
        final class FailingPUT: TelemetryTransport, @unchecked Sendable {
            let inner: StubTelemetryTransport
            init(_ i: StubTelemetryTransport) { inner = i }
            func sendTelemetryBatch(_ body: Data) async throws -> TelemetryBatchResult { try await inner.sendTelemetryBatch(body) }
            func putTelemetryPreference(enabled: Bool) async throws { throw URLError(.notConnectedToInternet) }
            func sendTelemetryDiagnostic(_ body: Data) async throws {}
        }
        let offline = TelemetryClient(app: app, transport: FailingPUT(t),
                                      config: .init(queueURL: dir.appendingPathComponent("q.json")), defaults: defaults)
        await offline.setEnabled(false)
        XCTAssertNil(defaults.object(forKey: TelemetryPreference.confirmedKey))
        XCTAssertTrue(defaults.bool(forKey: TelemetryPreference.optOutPendingKey))
        // Next launch, online.
        let online = makeClient(t)
        await online.syncPreferenceIfNeeded()
        XCTAssertEqual(t.batchEventNames(), [["telemetry_opt_out"]])
        XCTAssertEqual(t.preferences, [false])
        XCTAssertFalse(defaults.bool(forKey: TelemetryPreference.optOutPendingKey))
    }

    func testLaunchSyncOnlyWhenDifferentFromConfirmed() async {
        let t = StubTelemetryTransport()
        let c = makeClient(t)
        await c.syncPreferenceIfNeeded()
        XCTAssertEqual(t.preferences, [], "enabled and never confirmed: the server default already matches")
        defaults.set(false, forKey: TelemetryPreference.confirmedKey)
        await c.syncPreferenceIfNeeded()
        XCTAssertEqual(t.preferences, [true])
        await c.syncPreferenceIfNeeded()
        XCTAssertEqual(t.preferences, [true])
    }

    // MARK: sending

    func testPayloadShapeMatchesContract() async throws {
        let t = StubTelemetryTransport()
        let clock = TestClock()
        defaults.set(clock.now.addingTimeInterval(-3 * 86_400 - 60), forKey: TelemetryInstall.firstLaunchKey)
        let c = makeClient(t, clock: clock)
        await c.record(.appLaunch(firstLaunch: false, at: clock.now))
        await c.record(.networkSwitch(from: .wifi, to: .cellular, recoveryMs: 812.4, at: clock.now))
        await c.flush()
        let body = try XCTUnwrap(t.batchJSON().first)
        XCTAssertEqual(Set(body.keys), ["app", "events"])
        let appObj = try XCTUnwrap(body["app"] as? [String: Any])
        XCTAssertEqual(appObj["platform"] as? String, "mac")
        XCTAssertEqual(appObj["version"] as? String, "0.1.0")
        XCTAssertEqual(appObj["build"] as? Int, 42)
        XCTAssertEqual(appObj["os"] as? String, "27.3.0")
        XCTAssertEqual(appObj["install_age_days"] as? Int, 3)
        let events = try XCTUnwrap(body["events"] as? [[String: Any]])
        XCTAssertEqual(events.count, 2)
        for e in events { XCTAssertEqual(Set(e.keys), ["name", "ts", "s", "n"]) }
        XCTAssertEqual(events[0]["name"] as? String, "app_launch")
        XCTAssertEqual(events[0]["ts"] as? Int64, Int64((clock.now.timeIntervalSince1970 * 1000).rounded()))
        XCTAssertEqual(events[0]["n"] as? [String: Double], ["first_launch": 0])
        XCTAssertEqual(events[1]["s"] as? [String: String], ["from": "wifi", "to": "cellular"])
        XCTAssertEqual(events[1]["n"] as? [String: Double], ["recovery_ms": 812, "black_frames": 0])
        XCTAssertLessThanOrEqual(t.batches[0].count, TelemetrySchema.maxBodyBytes)
    }

    func testFailureBacksOffAndHonours429() async {
        let t = StubTelemetryTransport()
        let clock = TestClock()
        let c = makeClient(t, clock: clock)
        await c.record(.feature(.fullscreen))
        t.batchErrors = [URLError(.timedOut)]
        await c.flush()
        XCTAssertTrue(t.batches.isEmpty)
        await c.flush()                       // still backing off (30 s)
        XCTAssertTrue(t.batches.isEmpty)
        clock.advance(31)
        t.batchErrors = [APIError(status: 429, code: "rate_limited", message: "", retryAfter: 600)]
        await c.flush()
        clock.advance(300)                    // backoff would be 60 s, but Retry-After says 600
        await c.flush()
        XCTAssertTrue(t.batches.isEmpty)
        clock.advance(301)
        await c.flush()
        XCTAssertEqual(t.batches.count, 1)
        let left = await c.queued.count
        XCTAssertEqual(left, 0)
    }

    func testRefusedBatchIsDropped() async {
        let t = StubTelemetryTransport()
        let c = makeClient(t)
        await c.record(.feature(.fullscreen))
        t.batchErrors = [APIError(status: 413, code: "too_large", message: "")]
        await c.flush()
        let left = await c.queued.count
        XCTAssertEqual(left, 0)
    }

    // MARK: session quality

    func testCollectorPercentilesAndFields() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var q = SessionQualityCollector(role: .host, peerPlatform: .ios, kind: .screen, network: .wired, startedAt: start, calendar: cal)
        for i in 1...100 {
            var s = SessionStats()
            s.rttMs = Double(i)
            s.fps = 30
            s.avgDecodeMs = 2
            s.path = .relayed
            s.localCandidateType = "relay"
            s.remoteCandidateType = "host"
            s.codec = "video/H264"
            s.width = 2560; s.height = 1600
            s.bytesReceived = Int64(i) * 1000
            s.bytesSent = Int64(i) * 10
            q.add(s)
        }
        let sum = q.summary(endReason: .hotkey, now: start.addingTimeInterval(125))
        XCTAssertEqual(sum.rttP50Ms, 50)
        XCTAssertEqual(sum.rttP95Ms, 95)
        XCTAssertEqual(sum.fpsP50, 30)
        XCTAssertEqual(sum.path, .relayed)
        XCTAssertEqual(sum.localType, .relay)
        XCTAssertEqual(sum.codec, .h264)
        XCTAssertEqual(sum.bytesIn, 100_000)
        XCTAssertEqual(sum.relayedBytes, 101_000)
        XCTAssertEqual(sum.durationS, 125)
        XCTAssertEqual(sum.localHour, cal.component(.hour, from: start))
        let e = TelemetryEvent.sessionQuality(sum)
        XCTAssertTrue(e.isValid)
        XCTAssertEqual(e.s["end_reason"], "hotkey")
        XCTAssertEqual(e.s["network"], "wired")
        XCTAssertNil(e.n["first_frame_ms"])

        let term = SessionQualityCollector(role: .client, peerPlatform: .mac, kind: .terminal).event(endReason: .peer)
        XCTAssertTrue(term.isValid)
        XCTAssertEqual(term.s["codec"], "none")
        XCTAssertNil(term.n["rtt_p50_ms"])
    }

    /// The open iPhone Duo from 2026-12-10: a 951×669 pt screen showing a 4:3 stream.
    func testSessionVideoForTheDuo() {
        var q = SessionQualityCollector(role: .client, peerPlatform: .mac, kind: .screen)
        q.note(view: SessionViewNote(widthPt: 951, heightPt: 669, scale: 3, resolution: .fit, displayWidthPx: 3840, displayHeightPx: 2160))
        for i in 1...20 {
            var s = SessionStats()
            s.fps = i <= 2 ? 2 : 30  // nearest rank: p5 of 21 samples is the 2nd lowest
            s.width = 1344; s.height = 1008
            s.framesDecoded = Int64(i) * 30
            s.jitterBufferMs = 12
            s.packetsReceived = Int64(i) * 99; s.packetsLost = Int64(i)
            s.freezeCount = i >= 10 ? 1 : 0; s.freezeS = i >= 10 ? 0.5 : 0
            s.pliCount = Int64(i / 5)
            q.add(s)
        }
        // A new stream (ICE restart) restarts WebRTC's counters: still counted forward.
        var s = SessionStats()
        s.fps = 30; s.width = 1920; s.height = 1080; s.framesDecoded = 30
        s.packetsReceived = 100; s.freezeCount = 1; s.freezeS = 0.25; s.pliCount = 1
        q.add(s)
        // Folded shut mid-session.
        q.note(view: SessionViewNote(widthPt: 466, heightPt: 678, scale: 3, resolution: .fit))

        let v = q.videoSummary()!
        XCTAssertEqual(v.resolution, .fit)
        XCTAssertEqual(v.viewWidthPt, 466)
        XCTAssertNil(v.displayWidthPx, "unknown display size isn't reported as 0")
        XCTAssertEqual(v.viewChanges, 1)
        XCTAssertEqual(v.resolutionChanges, 1)
        XCTAssertEqual(v.unusedViewPct!, (1 - (1344.0 / 1008) / (951.0 / 669)) * 100, accuracy: 0.01)
        XCTAssertEqual(v.fpsP5, 2)
        XCTAssertEqual(v.lossPct!, 20.0 * 100 / (20 + 1980 + 100), accuracy: 0.001)
        XCTAssertEqual(v.freezes, 2)
        XCTAssertEqual(v.freezeS, 0.75, accuracy: 0.001)
        XCTAssertEqual(v.pli, 5)
        XCTAssertEqual(v.jitterMsP50, 12)
        XCTAssertNil(v.limitation, "a receiver doesn't know why the sender held back")
        let e = TelemetryEvent.sessionVideo(v)
        XCTAssertTrue(e.isValid)
        XCTAssertEqual(e.n["unused_view_pct"], 6.2)
        XCTAssertNil(e.s["limitation"])

        let events = q.events(endReason: .user)
        XCTAssertEqual(events.map(\.name), [.sessionQuality, .sessionVideo])
        XCTAssertNil(SessionQualityCollector(role: .client, peerPlatform: .mac, kind: .terminal).videoSummary())
    }

    func testSessionVideoOnTheHost() {
        var q = SessionQualityCollector(role: .host, peerPlatform: .ios, kind: .screen)
        for (i, reason) in ["none", "bandwidth", "bandwidth", "cpu"].enumerated() {
            var s = SessionStats()
            s.fps = 30; s.width = 2560; s.height = 1600
            s.framesEncoded = Int64(i + 1) * 30
            s.avgEncodeMs = 4
            s.qualityLimitation = reason
            q.add(s)
        }
        let v = q.videoSummary()!
        XCTAssertEqual(v.limitation, .bandwidth)
        XCTAssertEqual(v.limitedPct, 75)
        XCTAssertEqual(v.encodeMsP50, 4)
        XCTAssertNil(v.unusedViewPct)
        XCTAssertEqual(v.resolution, .unknown)
        XCTAssertTrue(TelemetryEvent.sessionVideo(v).isValid)
        XCTAssertEqual(TelemetryLimitation(webRTC: "other"), .other)
        XCTAssertEqual(SessionQualityCollector.unusedPct(viewW: 100, viewH: 100, streamW: 16, streamH: 9), 43.75, accuracy: 0.001)
    }

    func testEndReasonMapping() {
        XCTAssertEqual(TelemetryEndReason(local: .user), .user)
        XCTAssertEqual(TelemetryEndReason(remote: .user), .peer)
        XCTAssertEqual(TelemetryEndReason(remote: .hotkey), .hotkey)
        XCTAssertEqual(TelemetryEndReason(local: .replaced), .other)
        XCTAssertEqual(TelemetryCodec(mimeType: "video/VP8"), .vp8)
        XCTAssertEqual(TelemetryCodec(mimeType: ""), .none)
        XCTAssertEqual(TelemetryCandidateType(webRTC: "weird"), .unknown)
    }

    // MARK: app fields

    func testAppInfoFields() {
        XCTAssertEqual(TelemetryAppInfo.cleanVersion("1.2"), "1.2.0")
        XCTAssertEqual(TelemetryAppInfo.cleanVersion("0.1.12"), "0.1.12")
        XCTAssertEqual(TelemetryAppInfo.cleanVersion("dev"), "0.0.0")
        XCTAssertEqual(TelemetryAppInfo.cleanVersion("1.2.3.4"), "0.0.0")
        let cur = TelemetryAppInfo.current(platform: .ios)
        XCTAssertNotNil(cur.os.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression))
    }

    func testFirstLaunchRegistration() {
        let now = Date()
        let first = TelemetryInstall.registerLaunch(defaults: defaults, now: now)
        XCTAssertTrue(first.isFirst)
        let second = TelemetryInstall.registerLaunch(defaults: defaults, now: now.addingTimeInterval(10 * 86_400))
        XCTAssertFalse(second.isFirst)
        XCTAssertEqual(TelemetryInstall.installAgeDays(defaults: defaults, now: now.addingTimeInterval(10 * 86_400 + 5)), 10)

        let upgradeSuite = "telemetry-upgrade-\(UUID().uuidString)"
        let upgrade = UserDefaults(suiteName: upgradeSuite)!
        defer { upgrade.removePersistentDomain(forName: upgradeSuite) }
        XCTAssertFalse(TelemetryInstall.registerLaunch(defaults: upgrade, existingInstall: true).isFirst)
    }

    func testOnboardingStepOncePerInstall() {
        XCTAssertFalse(Telemetry.hasRecordedOnboarding(.paired, defaults: defaults))
        Telemetry.onboarding(.paired, defaults: defaults)
        XCTAssertTrue(Telemetry.hasRecordedOnboarding(.paired, defaults: defaults))
    }

    // MARK: diagnostics

    func testCallStackFramesAreCompactAndPathFree() throws {
        let tree: [String: Any] = [
            "callStackPerThread": true,
            "callStacks": [
                ["threadAttributed": false, "callStackRootFrames": [["binaryName": "libsystem_kernel.dylib", "offsetIntoBinaryTextSegment": 4096, "address": 1]]],
                ["threadAttributed": true, "callStackRootFrames": [[
                    "binaryName": "Farhand", "offsetIntoBinaryTextSegment": 0x1a2b, "address": 99,
                    "subFrames": [
                        ["binaryName": "/Users/someone/build/Leaky.dylib", "symbol": "/Users/someone/x.swift", "address": 5],
                        ["binaryName": "FarhandCore", "symbol": "HostService.endSessionLocked", "address": 7],
                    ],
                ]]],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: tree)
        let text = try XCTUnwrap(TelemetryDiagnostic.frames(fromCallStackJSON: data))
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, "thread (crashed/attributed)")
        XCTAssertEqual(lines[1], "Farhand +0x1a2b")
        XCTAssertTrue(lines.contains("FarhandCore HostService.endSessionLocked"))
        XCTAssertTrue(lines.contains("libsystem_kernel.dylib +0x1000"))
        XCTAssertFalse(text.contains("/Users/"))

        let small = try XCTUnwrap(TelemetryDiagnostic.frames(fromCallStackJSON: data, maxChars: 40))
        XCTAssertLessThanOrEqual(small.count, 40)

        let d = TelemetryDiagnostic(kind: .crash, exceptionType: "1", terminationReason: "Namespace SIGNAL /Users/me/x",
                                    frames: String(repeating: "a", count: 9000))
        XCTAssertNil(d.terminationReason)
        XCTAssertEqual(d.frames?.count, TelemetrySchema.maxFramesChars)
    }

    func testDiagnosticRespectsSwitch() async throws {
        let t = StubTelemetryTransport()
        let c = makeClient(t)
        await c.sendDiagnostic(TelemetryDiagnostic(kind: .hang, frames: "Farhand +0x10"))
        XCTAssertEqual(t.diagnostics.count, 1)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: t.diagnostics[0]) as? [String: Any])
        XCTAssertEqual(obj["kind"] as? String, "hang")
        XCTAssertNotNil(obj["app"] as? [String: Any])
        await c.setEnabled(false)
        await c.sendDiagnostic(TelemetryDiagnostic(kind: .crash))
        XCTAssertEqual(t.diagnostics.count, 1)
    }
}

final class AppVersionTests: XCTestCase {
    /// Test runs register as "test", so the Worker keeps them out of product analytics.
    func testOutsideAFarhandBundleReportsTest() {
        XCTAssertEqual(AppVersion.current, "test")
        XCTAssertEqual(AppVersion.forBundle(Bundle(for: AppVersionTests.self)), "test")
    }

    /// A Farhand app reports its version when published (Release) and "dev" when built for
    /// development (Debug), so Xcode installs never count as users.
    func testDebugBuildsReportDev() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AppVersion-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let info: [String: Any] = ["CFBundleIdentifier": "ai.pmnotes.farhand.ios", "CFBundleShortVersionString": "0.1.17", "CFBundlePackageType": "BNDL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: dir.appendingPathComponent("Contents/Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: dir))
        XCTAssertEqual(AppVersion.forBundle(bundle, debugBuild: false, environment: .device), "0.1.17")
        XCTAssertEqual(AppVersion.forBundle(bundle, debugBuild: true, environment: .device), "dev")
        // A published build on the Simulator or in a virtual Mac (store shots, the test VM).
        XCTAssertEqual(AppVersion.forBundle(bundle, debugBuild: false, environment: .simulator), "sim")
        XCTAssertEqual(AppVersion.forBundle(bundle, debugBuild: false, environment: .virtualMachine), "vm")
        XCTAssertEqual(AppVersion.forBundle(bundle, debugBuild: true, environment: .simulator), "dev")
    }
}
