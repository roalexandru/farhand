import Foundation

// Typed mirror of protocol/telemetry/events.json (the allowlist the Worker enforces).
// Every raw value below is an allowed string from that file, and `TelemetrySchema`
// lists every field with its range. TelemetrySchemaTests loads the JSON and checks
// both directions, so a change on either side fails the build until they match.
// Never add content (screen, keys, clipboard, terminal text, window titles, file names,
// free text): every string is one of a fixed set of values.

public enum TelemetryEventName: String, CaseIterable, Codable, Sendable {
    case appLaunch = "app_launch"
    case onboarding
    case sessionQuality = "session_quality"
    case sessionVideo = "session_video"
    case networkSwitch = "network_switch"
    case feature
    case error
    case telemetryOptOut = "telemetry_opt_out"
}

public enum TelemetryPlatform: String, CaseIterable, Codable, Sendable {
    /// `android` is sent only by the Android client (android/); listed so the schema test matches events.json.
    case mac, ios, ipados, android
}

public enum OnboardingStep: String, CaseIterable, Codable, Sendable {
    case permissionsShown = "permissions_shown"
    case screenRecordingGranted = "screen_recording_granted"
    case accessibilityGranted = "accessibility_granted"
    case relaunchDone = "relaunch_done"
    case pairingCodeShown = "pairing_code_shown"
    case paired
    case skipped
}

public enum TelemetryRole: String, CaseIterable, Codable, Sendable {
    case host, client
}

public enum TelemetryPeerPlatform: String, CaseIterable, Codable, Sendable {
    case mac, ios, ipados, unknown, android

    /// From a TrustedPeer's platform (FHPlatform raw value). iPads register as iOS.
    public init(fhPlatform raw: Int) {
        switch FHPlatform(rawValue: raw) {
        case .macos?: self = .mac
        case .ios?: self = .ios
        case .android?: self = .android
        default: self = .unknown
        }
    }
}

public enum TelemetrySessionKind: String, CaseIterable, Codable, Sendable {
    case screen, terminal
}

public enum TelemetryPath: String, CaseIterable, Codable, Sendable {
    case direct, relayed, unknown

    public init(_ p: SessionStats.Path) {
        switch p {
        case .direct: self = .direct
        case .relayed: self = .relayed
        case .unknown: self = .unknown
        }
    }
}

/// `SessionStats.Route`: which entry of the fallback list carried the session.
public enum TelemetryRoute: String, CaseIterable, Codable, Sendable {
    case lan, ipv6, router, internet, relay, unknown

    public init(_ r: SessionStats.Route) { self = TelemetryRoute(rawValue: r.rawValue) ?? .unknown }
}

/// What the viewer asked the host's display to run at (session_video.resolution).
public enum TelemetryResolution: String, CaseIterable, Codable, Sendable {
    /// The Mac's own resolution.
    case native
    /// Fit Screen: picked from the viewer's screen shape and size.
    case fit
    /// One mode the viewer picked from the list.
    case mode
    case unknown
}

/// Why the host's encoder held back (WebRTC `qualityLimitationReason`, session_video.limitation).
public enum TelemetryLimitation: String, CaseIterable, Codable, Sendable {
    case none, cpu, bandwidth, other, unknown

    public init(webRTC s: String) {
        switch s.lowercased() {
        case "": self = .unknown
        case "none": self = .none
        case "cpu": self = .cpu
        case "bandwidth": self = .bandwidth
        default: self = .other
        }
    }
}

public enum TelemetryCandidateType: String, CaseIterable, Codable, Sendable {
    case host, srflx, prflx, relay, unknown

    /// From WebRTC's `candidateType` stat.
    public init(webRTC s: String) { self = Self(rawValue: s.lowercased()) ?? .unknown }
}

/// Network type of a session (session_quality.network).
public enum TelemetryNetwork: String, CaseIterable, Codable, Sendable {
    case wifi, cellular, wired, other, unknown
}

/// Network type before/after a switch (network_switch.from/to): adds "none" (offline).
public enum TelemetrySwitchNetwork: String, CaseIterable, Codable, Sendable {
    case wifi, cellular, wired, other, none, unknown

    public var sessionNetwork: TelemetryNetwork {
        switch self {
        case .wifi: .wifi
        case .cellular: .cellular
        case .wired: .wired
        case .other: .other
        case .none, .unknown: .unknown
        }
    }
}

public enum TelemetryCodec: String, CaseIterable, Codable, Sendable {
    case h264, hevc, vp8, vp9, av1, none, unknown

    /// From WebRTC's codec `mimeType` ("video/H264"); empty means no video was received/sent.
    public init(mimeType: String) {
        let m = mimeType.lowercased()
        if m.isEmpty { self = .none; return }
        let sub = m.split(separator: "/").last.map(String.init) ?? m
        switch sub {
        case "h264": self = .h264
        case "h265", "hevc": self = .hevc
        case "vp8": self = .vp8
        case "vp9": self = .vp9
        case "av1", "av1x": self = .av1
        default: self = .unknown
        }
    }
}

public enum TelemetryEndReason: String, CaseIterable, Codable, Sendable {
    case user, peer, hotkey, error, network, revoked, timeout, other

    /// Default mapping of a protocol end reason, seen from the side that ended the session.
    public init(local r: FHEndReason) {
        switch r {
        case .user, .hostPaused: self = .user
        case .hotkey: self = .hotkey
        case .revoked: self = .revoked
        case .error: self = .error
        default: self = .other
        }
    }

    /// End reason received from the other side.
    public init(remote r: FHEndReason) {
        switch r {
        case .user, .hostPaused: self = .peer
        case .hotkey: self = .hotkey
        case .revoked: self = .revoked
        case .error: self = .error
        default: self = .other
        }
    }
}

public enum TelemetryFeature: String, CaseIterable, Codable, Sendable {
    case inputTrackpad = "input_trackpad"
    case inputTouch = "input_touch"
    case inputPan = "input_pan"
    case keyboardOpened = "keyboard_opened"
    case zoomUsed = "zoom_used"
    case terminalOpened = "terminal_opened"
    case alwaysRelayOn = "always_relay_on"
    case ctrlCmdSwapOn = "ctrl_cmd_swap_on"
    case checkUpdates = "check_updates"
    case fullscreen
    case clipboardSync = "clipboard_sync"
    case displaySwitched = "display_switched"
    case filesSent = "files_sent"
    case filesReceived = "files_received"
    case resolutionChanged = "resolution_changed"
    case privacyScreen = "privacy_screen"
    case zoomDetail = "zoom_detail"
    case zoomDetailFallback = "zoom_detail_fallback"
}

public enum TelemetryErrorCode: String, CaseIterable, Codable, Sendable {
    case iceFailed = "ice_failed"
    case signalingTimeout = "signaling_timeout"
    case signalingClosed = "signaling_closed"
    case authFailed = "auth_failed"
    case pairingFailed = "pairing_failed"
    case captureFailed = "capture_failed"
    case permissionMissing = "permission_missing"
    case decodeFailed = "decode_failed"
    case terminalFailed = "terminal_failed"
    case updateFailed = "update_failed"
    case other
    /// Capture stopped mid-session (display slept, locked or changed) and was restarted.
    case captureRestarted = "capture_restarted"
    /// The Mac refused a connection attempt as too soon after the last (its offer throttle),
    /// after the client's own retries.
    case hostBusy = "host_busy"
}

public enum TelemetryDiagnosticKind: String, CaseIterable, Codable, Sendable {
    case crash, hang
    case cpuException = "cpu_exception"
    case diskWriteException = "disk_write_exception"
    case appLaunch = "app_launch"
}

// MARK: - Schema

/// The allowlist as Swift data: field names and allowed values / ranges per event.
/// `TelemetryEvent.isValid` checks every event against it before it is queued.
public enum TelemetrySchema {
    public struct Event: Sendable, Equatable {
        public var strings: [String: [String]]
        public var numbers: [String: ClosedRange<Double>]
    }

    public static let maxEventsPerBatch = 50
    public static let maxBodyBytes = 65_536
    public static let maxEventAgeDays = 7
    public static let maxStringChars = 64
    public static let maxFramesChars = 8192

    static func values<E: CaseIterable & RawRepresentable>(_: E.Type) -> [String] where E.RawValue == String {
        E.allCases.map(\.rawValue)
    }

    public static let events: [TelemetryEventName: Event] = [
        .appLaunch: Event(strings: [:], numbers: ["first_launch": 0...1]),
        .onboarding: Event(strings: ["step": values(OnboardingStep.self)],
                           numbers: ["seconds_since_first_launch": 0...31_536_000]),
        .sessionQuality: Event(
            strings: [
                "role": values(TelemetryRole.self),
                "peer_platform": values(TelemetryPeerPlatform.self),
                "kind": values(TelemetrySessionKind.self),
                "path": values(TelemetryPath.self),
                "local_type": values(TelemetryCandidateType.self),
                "remote_type": values(TelemetryCandidateType.self),
                "network": values(TelemetryNetwork.self),
                "codec": values(TelemetryCodec.self),
                "end_reason": values(TelemetryEndReason.self),
                "route": values(TelemetryRoute.self),
            ],
            numbers: [
                "first_frame_ms": 0...600_000,
                "rtt_p50_ms": 0...60_000,
                "rtt_p95_ms": 0...60_000,
                "fps_p50": 0...240,
                "width": 0...16_384,
                "height": 0...16_384,
                "decode_ms_p50": 0...10_000,
                "bytes_in": 0...10_000_000_000_000,
                "bytes_out": 0...10_000_000_000_000,
                "relayed_bytes": 0...10_000_000_000_000,
                "duration_s": 0...604_800,
                "local_hour": 0...23,
            ]),
        .sessionVideo: Event(
            strings: [
                "role": values(TelemetryRole.self),
                "resolution": values(TelemetryResolution.self),
                "limitation": values(TelemetryLimitation.self),
            ],
            numbers: [
                "view_w_pt": 0...10_000,
                "view_h_pt": 0...10_000,
                "view_scale": 0...4,
                "display_w": 0...16_384,
                "display_h": 0...16_384,
                "unused_view_pct": 0...100,
                "fps_p5": 0...240,
                "loss_pct": 0...100,
                "freezes": 0...1_000_000,
                "freeze_s": 0...604_800,
                "pli": 0...1_000_000,
                "jitter_ms_p50": 0...10_000,
                "encode_ms_p50": 0...10_000,
                "resolution_changes": 0...10_000,
                "view_changes": 0...10_000,
                "limited_pct": 0...100,
            ]),
        .networkSwitch: Event(strings: ["from": values(TelemetrySwitchNetwork.self), "to": values(TelemetrySwitchNetwork.self)],
                              numbers: ["recovery_ms": 0...600_000, "black_frames": 0...1_000_000]),
        .feature: Event(strings: ["name": values(TelemetryFeature.self)], numbers: ["count": 1...100_000]),
        .error: Event(strings: ["code": values(TelemetryErrorCode.self)], numbers: [:]),
        .telemetryOptOut: Event(strings: [:], numbers: [:]),
    ]

    public static let platforms = values(TelemetryPlatform.self)
    public static let diagnosticKinds = values(TelemetryDiagnosticKind.self)
}

// MARK: - Event

/// One allowlisted event. Build it with the typed constructors below, never by hand.
public struct TelemetryEvent: Codable, Sendable, Equatable {
    public var name: TelemetryEventName
    /// Milliseconds since 1970.
    public var ts: Int64
    public var s: [String: String]
    public var n: [String: Double]

    init(_ name: TelemetryEventName, at date: Date = Date(), s: [String: String] = [:], n: [String: Double] = [:]) {
        self.name = name
        self.ts = Int64((date.timeIntervalSince1970 * 1000).rounded())
        self.s = s
        // Clamp to the schema's ranges so a wild measurement never gets the event rejected.
        var clamped: [String: Double] = [:]
        let ranges = TelemetrySchema.events[name]?.numbers ?? [:]
        for (k, v) in n where v.isFinite {
            if let r = ranges[k] { clamped[k] = min(max(v, r.lowerBound), r.upperBound) } else { clamped[k] = v }
        }
        self.n = clamped
    }

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(ts) / 1000) }

    /// Every field is in the allowlist and every value allowed.
    public var isValid: Bool {
        guard let schema = TelemetrySchema.events[name] else { return false }
        for (k, v) in s {
            guard let allowed = schema.strings[k], allowed.contains(v), v.count <= TelemetrySchema.maxStringChars else { return false }
        }
        for (k, v) in n {
            guard let r = schema.numbers[k], v.isFinite, r.contains(v) else { return false }
        }
        return true
    }

    // MARK: constructors

    public static func appLaunch(firstLaunch: Bool, at date: Date = Date()) -> TelemetryEvent {
        TelemetryEvent(.appLaunch, at: date, n: ["first_launch": firstLaunch ? 1 : 0])
    }

    public static func onboarding(_ step: OnboardingStep, secondsSinceFirstLaunch: Double, at date: Date = Date()) -> TelemetryEvent {
        TelemetryEvent(.onboarding, at: date, s: ["step": step.rawValue],
                       n: ["seconds_since_first_launch": secondsSinceFirstLaunch.rounded()])
    }

    public static func networkSwitch(from: TelemetrySwitchNetwork, to: TelemetrySwitchNetwork, recoveryMs: Double,
                                     blackFrames: Int = 0, at date: Date = Date()) -> TelemetryEvent {
        TelemetryEvent(.networkSwitch, at: date, s: ["from": from.rawValue, "to": to.rawValue],
                       n: ["recovery_ms": recoveryMs.rounded(), "black_frames": Double(blackFrames)])
    }

    public static func feature(_ f: TelemetryFeature, count: Int = 1, at date: Date = Date()) -> TelemetryEvent {
        TelemetryEvent(.feature, at: date, s: ["name": f.rawValue], n: ["count": Double(count)])
    }

    public static func error(_ code: TelemetryErrorCode, at date: Date = Date()) -> TelemetryEvent {
        TelemetryEvent(.error, at: date, s: ["code": code.rawValue])
    }

    public static func optOut(at date: Date = Date()) -> TelemetryEvent {
        TelemetryEvent(.telemetryOptOut, at: date)
    }

    public static func sessionQuality(_ q: SessionQualitySummary, at date: Date = Date()) -> TelemetryEvent {
        var s: [String: String] = [
            "role": q.role.rawValue,
            "peer_platform": q.peerPlatform.rawValue,
            "kind": q.kind.rawValue,
            "path": q.path.rawValue,
            "local_type": q.localType.rawValue,
            "remote_type": q.remoteType.rawValue,
            "network": q.network.rawValue,
            "codec": q.codec.rawValue,
            "end_reason": q.endReason.rawValue,
            "route": q.route.rawValue,
        ]
        s = s.filter { !$0.value.isEmpty }
        var n: [String: Double] = [
            "bytes_in": Double(q.bytesIn),
            "bytes_out": Double(q.bytesOut),
            "relayed_bytes": Double(q.relayedBytes),
            "duration_s": q.durationS.rounded(),
            "local_hour": Double(q.localHour),
        ]
        func put(_ k: String, _ v: Double?, _ scale: Double = 1) {
            if let v { n[k] = (v * scale).rounded() / scale }
        }
        put("first_frame_ms", q.firstFrameMs)
        put("rtt_p50_ms", q.rttP50Ms, 10)
        put("rtt_p95_ms", q.rttP95Ms, 10)
        put("fps_p50", q.fpsP50, 10)
        put("decode_ms_p50", q.decodeMsP50, 100)
        put("width", q.width.map(Double.init))
        put("height", q.height.map(Double.init))
        return TelemetryEvent(.sessionQuality, at: date, s: s, n: n)
    }
}

extension TelemetryEvent {
    public static func sessionVideo(_ v: SessionVideoSummary, at date: Date = Date()) -> TelemetryEvent {
        var s = ["role": v.role.rawValue, "resolution": v.resolution.rawValue]
        if let l = v.limitation { s["limitation"] = l.rawValue }
        var n: [String: Double] = [
            "freezes": Double(v.freezes),
            "freeze_s": (v.freezeS * 10).rounded() / 10,
            "pli": Double(v.pli),
            "resolution_changes": Double(v.resolutionChanges),
            "view_changes": Double(v.viewChanges),
        ]
        func put(_ k: String, _ v: Double?, _ scale: Double = 1) {
            if let v, v.isFinite { n[k] = (v * scale).rounded() / scale }
        }
        put("view_w_pt", v.viewWidthPt)
        put("view_h_pt", v.viewHeightPt)
        put("view_scale", v.viewScale, 100)
        put("display_w", v.displayWidthPx.map(Double.init))
        put("display_h", v.displayHeightPx.map(Double.init))
        put("unused_view_pct", v.unusedViewPct, 10)
        put("fps_p5", v.fpsP5, 10)
        put("loss_pct", v.lossPct, 100)
        put("jitter_ms_p50", v.jitterMsP50, 10)
        put("encode_ms_p50", v.encodeMsP50, 100)
        put("limited_pct", v.limitedPct, 10)
        return TelemetryEvent(.sessionVideo, at: date, s: s, n: n)
    }
}

/// Inputs of a session_video event (screen sessions): how the picture fitted the viewer's
/// screen and how smooth it was. No content: sizes, counts and shares only.
public struct SessionVideoSummary: Sendable, Equatable {
    public var role: TelemetryRole
    public var resolution: TelemetryResolution = .unknown
    /// Most frequent reason the encoder held back while it did (host); nil when unknown.
    public var limitation: TelemetryLimitation?
    public var viewWidthPt: Double?
    public var viewHeightPt: Double?
    public var viewScale: Double?
    public var displayWidthPx: Int?
    public var displayHeightPx: Int?
    /// Median share of the view the whole picture leaves empty (black bars) when fitted.
    public var unusedViewPct: Double?
    public var fpsP5: Double?
    public var lossPct: Double?
    public var freezes: Int64 = 0
    public var freezeS: Double = 0
    public var pli: Int64 = 0
    public var jitterMsP50: Double?
    public var encodeMsP50: Double?
    public var resolutionChanges = 0
    public var viewChanges = 0
    public var limitedPct: Double?

    public init(role: TelemetryRole) { self.role = role }
}

/// What the viewer's screen looks like, for session_video (the app reports it as it changes).
public struct SessionViewNote: Sendable, Equatable {
    public var widthPt: Double
    public var heightPt: Double
    public var scale: Double
    public var resolution: TelemetryResolution
    public var displayWidthPx: Int
    public var displayHeightPx: Int

    public init(widthPt: Double, heightPt: Double, scale: Double, resolution: TelemetryResolution,
                displayWidthPx: Int = 0, displayHeightPx: Int = 0) {
        self.widthPt = widthPt; self.heightPt = heightPt; self.scale = scale
        self.resolution = resolution
        self.displayWidthPx = displayWidthPx; self.displayHeightPx = displayHeightPx
    }
}

/// Inputs of a session_quality event, collected by `SessionQualityCollector`.
public struct SessionQualitySummary: Sendable, Equatable {
    public var role: TelemetryRole
    public var peerPlatform: TelemetryPeerPlatform
    public var kind: TelemetrySessionKind
    public var path: TelemetryPath = .unknown
    public var route: TelemetryRoute = .unknown
    public var localType: TelemetryCandidateType = .unknown
    public var remoteType: TelemetryCandidateType = .unknown
    public var network: TelemetryNetwork = .unknown
    public var codec: TelemetryCodec = .none
    public var endReason: TelemetryEndReason = .other
    public var firstFrameMs: Double?
    public var rttP50Ms: Double?
    public var rttP95Ms: Double?
    public var fpsP50: Double?
    public var decodeMsP50: Double?
    public var width: Int?
    public var height: Int?
    public var bytesIn: Int64 = 0
    public var bytesOut: Int64 = 0
    public var relayedBytes: Int64 = 0
    public var durationS: Double = 0
    public var localHour: Int = 0

    public init(role: TelemetryRole, peerPlatform: TelemetryPeerPlatform, kind: TelemetrySessionKind) {
        self.role = role
        self.peerPlatform = peerPlatform
        self.kind = kind
    }
}

// MARK: - App fields

/// The `app` object sent with every batch and diagnostic.
public struct TelemetryAppInfo: Codable, Sendable, Equatable {
    public var platform: TelemetryPlatform
    public var version: String
    public var build: Int
    public var os: String
    public var installAgeDays: Int

    enum CodingKeys: String, CodingKey {
        case platform, version, build, os, installAgeDays = "install_age_days"
    }

    public init(platform: TelemetryPlatform, version: String, build: Int, os: String, installAgeDays: Int = 0) {
        self.platform = platform
        self.version = Self.cleanVersion(version)
        self.build = min(max(build, 0), 100_000_000)
        self.os = os
        self.installAgeDays = min(max(installAgeDays, 0), 100_000)
    }

    /// From the main bundle and the running OS.
    public static func current(platform: TelemetryPlatform, bundle: Bundle = .main) -> TelemetryAppInfo {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Int(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return TelemetryAppInfo(platform: platform, version: version, build: build,
                                os: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)")
    }

    /// "1.2" -> "1.2.0"; anything that isn't digits and dots -> "0.0.0" (the schema wants x.y.z).
    static func cleanVersion(_ v: String) -> String {
        let parts = v.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && Int($0) != nil }) else {
            return "0.0.0"
        }
        return (parts + Array(repeating: "0", count: 3 - parts.count)).joined(separator: ".")
    }
}

/// First-launch date, kept in UserDefaults for install_age_days and the onboarding funnel.
public enum TelemetryInstall {
    public static let firstLaunchKey = "telemetry.firstLaunchDate"

    /// Records the first launch if there is none yet. `existingInstall` marks an install
    /// that predates telemetry (an upgrade), which isn't counted as a first launch.
    /// Returns the first-launch date and whether this launch is the first.
    @discardableResult
    public static func registerLaunch(defaults: UserDefaults = .standard, existingInstall: Bool = false,
                                      now: Date = Date()) -> (firstLaunch: Date, isFirst: Bool) {
        if let d = defaults.object(forKey: firstLaunchKey) as? Date { return (d, false) }
        defaults.set(now, forKey: firstLaunchKey)
        return (now, !existingInstall)
    }

    public static func firstLaunchDate(defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: firstLaunchKey) as? Date
    }

    public static func installAgeDays(defaults: UserDefaults = .standard, now: Date = Date()) -> Int {
        guard let d = firstLaunchDate(defaults: defaults) else { return 0 }
        return max(0, Int(now.timeIntervalSince(d) / 86_400))
    }

    public static func secondsSinceFirstLaunch(defaults: UserDefaults = .standard, now: Date = Date()) -> Double {
        guard let d = firstLaunchDate(defaults: defaults) else { return 0 }
        return max(0, now.timeIntervalSince(d))
    }
}
