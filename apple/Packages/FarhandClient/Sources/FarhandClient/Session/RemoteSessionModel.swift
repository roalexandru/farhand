import CoreGraphics
import FarhandCore
import Foundation
import SwiftUI
@preconcurrency import WebRTC

/// UI-facing model for one remote-control session, shared by the Mac client
/// window and the iPhone app. Owns the video view, viewport and gesture
/// interpreter and forwards input to `ClientSession`.
@MainActor
public final class RemoteSessionModel: NSObject, ObservableObject {
    public enum Display: Equatable {
        case connecting(String)
        case live
        case reconnecting
        case ended(String)
        case failed(String)
    }

    @Published public private(set) var display: Display = .connecting("Starting…")
    @Published public private(set) var stats = SessionStats()
    @Published public private(set) var hasLiveFrame = false
    @Published public private(set) var placeholder: CGImage?
    @Published public private(set) var hostStatus = FHHostStatus()
    @Published public private(set) var viewport = Viewport()
    @Published public private(set) var firstFrameMs: Double?
    @Published public private(set) var lastRecoveryMs: Double?
    @Published public var sticky = StickyModifiers()
    @Published public private(set) var quality: FHQualityPreset = .auto

    public let host: TrustedPeer
    public let videoView = FarhandVideoView()
    public var interpreter = TrackpadInterpreter()
    /// Light haptic hook fired when the first live frame lands.
    public var onFirstFrame: (() -> Void)?
    public var onEnded: (() -> Void)?

    public private(set) var session: ClientSession?
    /// zoom_used goes out once per session.
    private var zoomReported = false
    private let makeSession: () -> ClientSession
    private var track: RTCVideoTrack?

    public init(host: TrustedPeer, makeSession: @escaping () -> ClientSession) {
        self.host = host
        self.makeSession = makeSession
        self.placeholder = SnapshotStore.load(hostID: host.deviceID)
        super.init()
        videoView.onFrame = { [weak self] in self?.frameDrawn() }
        videoView.onVideoSize = { [weak self] size in self?.videoSizeChanged(size) }
    }

    /// A real session over the Worker for a paired host.
    public convenience init(host: TrustedPeer, identity: DeviceIdentity, api: APIClient, options: FHSessionOptions = FHSessionOptions()) {
        self.init(host: host) {
            let transport = SignalingClient(hostID: host.deviceID, api: api)
            let s = ClientSession(host: host, identity: identity, transport: transport) {
                try await api.iceConfig(forceRelay: options.forceRelay)
            }
            s.options = options
            return s
        }
    }

    // MARK: lifecycle

    public func start() {
        guard session == nil else { return }
        let s = makeSession()
        s.delegate = self
        session = s
        zoomReported = false
        quality = s.options.quality.preset
        display = .connecting("Finding your Mac…")
        SessionMetricsLog.record("connect", ["host": host.name, "force_relay": s.options.forceRelay])
        s.connect()
    }

    public func end() {
        saveSnapshot()
        session?.end()
    }

    public func reconnect() { session?.reconnect() }

    public func setQuality(_ p: FHQualityPreset) {
        quality = p
        session?.setQuality(p)
    }

    // MARK: viewport

    public func layout(viewSize: CGSize, backingScale: CGFloat) {
        interpreter.viewport.viewSize = viewSize
        interpreter.viewport.viewScale = backingScale
        interpreter.viewport.clampCenter()
        applyViewport()
    }

    public func setScaleMode(_ m: Viewport.Mode) {
        interpreter.viewport.mode = m
        interpreter.viewport.zoom = 1
        interpreter.viewport.center = m == .actual ? interpreter.cursor : CGPoint(x: 0.5, y: 0.5)
        interpreter.viewport.clampCenter()
        applyViewport()
    }

    public func resetZoom() {
        interpreter.viewport.zoom = 1
        interpreter.viewport.clampCenter()
        applyViewport()
    }

    func applyViewport() {
        viewport = interpreter.viewport
        if viewport.zoom > 1.01, !zoomReported {
            zoomReported = true
            Telemetry.feature(.zoomUsed)
        }
        videoView.setTransform(viewport.ndcTransform)
    }

    private func videoSizeChanged(_ size: CGSize) {
        interpreter.viewport.remoteSize = size
        interpreter.viewport.clampCenter()
        applyViewport()
    }

    // MARK: input

    /// Feed gesture-interpreter output.
    public func perform(_ actions: [PointerAction]) {
        for a in actions { perform(a) }
    }

    private func perform(_ a: PointerAction) {
        switch a {
        case .move(let p):
            session?.move(x: Float(p.x), y: Float(p.y))
        case .viewportChanged:
            applyViewport()
        case .button(_, let down, _, _):
            guard let m = a.channelMessage?.message else { return }
            if down {
                send(sticky.pressMessages() + [m])
            } else {
                send([m])
                if !sticky.isEmpty { send(sticky.releaseMessages()) }
            }
        case .scroll:
            if let m = a.channelMessage?.message { send([m]) }
        }
    }

    /// Absolute pointer (Mac client): view point -> remote.
    public func pointerMoved(toView p: CGPoint) {
        let n = viewport.remotePoint(fromView: p)
        interpreter.setCursor(n)
        session?.move(x: Float(n.x), y: Float(n.y))
    }

    public func send(_ messages: [FHChannelMessage]) {
        for m in messages { session?.send(m) }
    }

    /// Key with sticky modifiers applied (iPhone toolbar).
    public func tapKey(usage: UInt32, modifiers: UInt32 = 0) {
        send(sticky.wrap(KeyMapping.tap(usage: usage, modifiers: modifiers)))
    }

    /// Soft-keyboard text. With ⌘/⌃ latched, sends real key events so shortcuts work.
    public func type(_ text: String) {
        if let u = KeyMapping.softKeyUsage(for: text) { return tapKey(usage: u) }
        if sticky.isEmpty { return send([Channel.text(text)]) }
        for ch in text.lowercased() {
            if let u = KeyMapping.usage(forCharacter: ch) { tapKey(usage: u) } else { send([Channel.text(String(ch))]) }
        }
    }

    // MARK: frames

    private func frameDrawn() {
        session?.markFirstFrame()
        if !hasLiveFrame {
            hasLiveFrame = true
            onFirstFrame?()
        }
        if firstFrameMs == nil || display == .live { refreshTimingsThrottled() }
    }

    private var lastTimingRefresh = Date.distantPast
    private func refreshTimingsThrottled() {
        guard Date().timeIntervalSince(lastTimingRefresh) > 0.5 else { return }
        lastTimingRefresh = Date()
        refreshTimings()
    }

    func refreshTimings() {
        guard let s = session else { return }
        s.queue.async { [weak self] in
            let t = s.timings
            DispatchQueue.main.async { self?.applyTimings(t) }
        }
    }

    private func applyTimings(_ t: ClientTimings) {
        if firstFrameMs == nil, let ms = t.firstFrameMs {
            SessionMetricsLog.record("first_frame", ["ms": ms.rounded(), "host": host.name])
        }
        if let ms = t.lastRecoveryMs, ms != lastRecoveryMs {
            var f: [String: Any] = ["ms": ms.rounded(), "host": host.name]
            for (k, v) in t.lastRecoverySteps { f["at_\(k)"] = v }
            SessionMetricsLog.record("recovery", f)
        }
        firstFrameMs = t.firstFrameMs
        lastRecoveryMs = t.lastRecoveryMs
    }

    private var lastStatsLog = Date.distantPast
    private func logStats(_ s: SessionStats) {
        guard display == .live || display == .reconnecting, Date().timeIntervalSince(lastStatsLog) >= 5 else { return }
        lastStatsLog = Date()
        SessionMetricsLog.record("stats", SessionMetricsLog.fields(s))
    }

    /// Stores a downscaled, blurred copy of the last frame (SnapshotStore) and uses that
    /// same obscured copy as the placeholder, so no sharp frame outlives the session.
    public func saveSnapshot() {
        if let img = videoView.snapshot(), let stored = SnapshotStore.save(img, hostID: host.deviceID) {
            placeholder = stored
        }
    }

    // MARK: session events

    func handlePhase(_ phase: ClientPhase) {
        switch phase {
        case .idle: display = .connecting("Starting…")
        case .connecting(let s): display = .connecting(s)
        case .live:
            display = .live
            refreshTimings()
        case .reconnecting: display = .reconnecting
        case .ended(let r):
            saveSnapshot()
            SessionMetricsLog.record("end", ["reason": "\(r)", "host": host.name])
            display = .ended(Self.describe(r))
            onEnded?()
        case .failed(let s):
            saveSnapshot()
            SessionMetricsLog.record("failed", ["message": s, "host": host.name])
            display = .failed(s)
        }
    }

    func attach(_ track: RTCVideoTrack) {
        self.track?.remove(videoView)
        self.track = track
        track.add(videoView)
    }

    func handleMessage(_ message: FHChannelMessage) {
        switch message.kind {
        case .cursor(let c)?:
            interpreter.setCursor(CGPoint(x: CGFloat(c.x), y: CGFloat(c.y)))
        case .hostStatus(let s)?:
            hostStatus = s
        default:
            break
        }
    }

    static func describe(_ r: FHEndReason) -> String {
        switch r {
        case .user: "Session ended"
        case .hotkey: "Ended on the Mac (hotkey)"
        case .revoked: "This device was removed from the Mac"
        case .hostPaused: "Remote control is paused on the Mac"
        case .replaced: "Another session took over"
        case .error: "Session ended by an error"
        default: "Session ended"
        }
    }
}

extension RemoteSessionModel: ClientSessionDelegate {
    // ClientSession delivers on its delegateQueue, which is main.
    nonisolated public func client(_ session: ClientSession, didChange phase: ClientPhase) {
        MainActor.assumeIsolated { self.handlePhase(phase) }
    }

    nonisolated public func client(_ session: ClientSession, didReceiveVideo track: RTCVideoTrack) {
        MainActor.assumeIsolated { self.attach(track) }
    }

    nonisolated public func client(_ session: ClientSession, didReceive message: FHChannelMessage) {
        MainActor.assumeIsolated { self.handleMessage(message) }
    }

    nonisolated public func client(_ session: ClientSession, didUpdate stats: SessionStats) {
        MainActor.assumeIsolated {
            self.stats = stats
            self.logStats(stats)
        }
    }
}
