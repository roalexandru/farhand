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
    /// The host's displays (DisplayList) and the captured one; a menu shows when there are several.
    @Published public private(set) var displays: [FHDisplayInfo] = []
    @Published public private(set) var currentDisplayID: UInt32 = 0
    /// What the host supports (files, display switching); all false for older hosts.
    @Published public private(set) var hostFeatures = FHHostFeatures()
    /// Resolutions the shown display can run at (empty if the host doesn't allow it).
    @Published public private(set) var resolutionModes: [FHDisplayMode] = []
    /// The host's display runs at a resolution this client asked for.
    @Published public private(set) var resolutionChanged = false
    /// The resolution wanted for this host (kept per host); `.host` by default.
    @Published public private(set) var resolution: ResolutionChoice
    /// The privacy screen wanted on this host (kept per host); `.off` by default. What the
    /// Mac actually shows is `hostStatus.privacyScreen`.
    @Published public private(set) var privacyChoice: FHPrivacyScreen
    /// The latest file or clipboard transfer, for a status pill; nil when there is nothing to say.
    @Published public private(set) var transferStatus: TransferStatus?
    /// Files received from the host in this session, newest last.
    @Published public private(set) var receivedFiles: [URL] = []
    /// Where files from the host are saved (iPhone: Documents, shown in the Files app;
    /// Mac: Downloads). Set before `start()`.
    public var incomingDirectory: URL?

    public struct TransferStatus: Equatable {
        public var text: String
        /// 0...1 while a transfer runs, nil for a result.
        public var fraction: Double?
        public var isError = false
        public var canCancel: Bool { fraction != nil }
    }

    public let host: TrustedPeer
    /// The Unlock button's flow (saved password, prompt) for this Mac.
    public private(set) lazy var unlocker = UnlockController(model: self)
    public let videoView = FarhandVideoView()
    public var interpreter = TrackpadInterpreter()
    /// Light haptic hook fired when the first live frame lands.
    public var onFirstFrame: (() -> Void)?
    public var onEnded: (() -> Void)?
    /// What an unexpected disconnect does (set from `MacPreferences.onDisconnect`).
    public var onDisconnect: DisconnectBehavior = .ask
    /// Set when `onDisconnect` is `.close` and the connection was lost: the screen should go.
    @Published public private(set) var wantsClose = false
    /// Automatic attempts since the session was last live.
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?

    public private(set) var session: ClientSession?
    /// zoom_used goes out once per session.
    private var zoomReported = false
    private let makeSession: () -> ClientSession
    private var track: RTCVideoTrack?
    /// The view's size in points and its pixels per point: what "Fit" targets.
    private var viewSize: CGSize = .zero
    private var viewScale: CGFloat = 2
    /// Fits again once the view has kept a new size for a moment (an iPhone Duo opened
    /// or closed, a rotation, an iPad window resized), not on every step of a resize.
    private var refitTask: Task<Void, Never>?
    /// The last SetResolution sent ("display:choice") and when, so a host that refuses
    /// it isn't asked again on every DisplayList.
    private var sentResolution: (key: String, at: Date)?
    /// The privacy screen last asked of the host in this session.
    private var sentPrivacy: FHPrivacyScreen?
    /// Zoom detail: the host streams the zoomed-in area at more detail.
    private(set) lazy var zoomDetail: ZoomDetailController = {
        let z = ZoomDetailController(renderer: videoView) { [weak self] m in self?.session?.send(m) }
        z.onFirstShown = { [weak self] in
            guard let self, !self.zoomDetailReported else { return }
            self.zoomDetailReported = true
            Telemetry.feature(.zoomDetail)
        }
        z.onFallback = { Telemetry.feature(.zoomDetailFallback) }
        return z
    }()
    private var zoomDetailReported = false

    public init(host: TrustedPeer, makeSession: @escaping () -> ClientSession) {
        self.host = host
        self.makeSession = makeSession
        self.placeholder = SnapshotStore.load(hostID: host.deviceID)
        self.resolution = ResolutionChoice.load(hostID: host.deviceID)
        self.privacyChoice = PrivacyChoice.load(hostID: host.deviceID)
        super.init()
        videoView.onFrame = { [weak self] in self?.frameDrawn() }
        videoView.onVideoSize = { [weak self] size in self?.videoSizeChanged(size) }
        videoView.onAreaFrame = { [weak self] g in self?.zoomDetail.areaDrawn(g) }
        videoView.onWholeFrame = { [weak self] in self?.zoomDetail.wholeDrawn() }
    }

    /// A real session over the Worker for a paired host.
    public convenience init(host: TrustedPeer, identity: DeviceIdentity, api: APIClient, options: FHSessionOptions = FHSessionOptions()) {
        self.init(host: host) {
            let transport = SignalingClient(hostID: host.deviceID, api: api)
            let s = ClientSession(host: host, identity: identity, transport: transport) {
                try await api.iceConfig(forceRelay: options.forceRelay)
            }
            var options = options
            // The quality chosen for this Mac, unless the caller set one.
            if options.quality.preset == .auto { options.quality.preset = MacPreferences.quality(hostID: host.deviceID) }
            // Shared clipboard: the Mac sends text copied on it, if its owner allows that.
            options.clipboardSync = !options.terminalOnly && ClipboardSharing.enabled(for: host.deviceID)
            options.afterSession = MacPreferences.afterSession(hostID: host.deviceID)
            s.options = options
            return s
        }
    }

    // MARK: lifecycle

    public func start() {
        guard session == nil else { return }
        let s = makeSession()
        s.delegate = self
        s.incomingDirectory = incomingDirectory
        session = s
        zoomReported = false
        zoomDetailReported = false
        zoomDetail.reset()
        quality = s.options.quality.preset
        display = .connecting("Finding your Mac…")
        SessionMetricsLog.record("connect", ["host_id": host.deviceID, "force_relay": s.options.forceRelay])
        s.connect()
    }

    /// A new session after this one ended or failed (Reconnect, or automatically).
    public func restart() {
        reconnectTask?.cancel()
        reconnectTask = nil
        switch display {
        case .ended, .failed: break
        default: return
        }
        session?.delegate = nil
        session = nil
        track?.remove(videoView)
        track = nil
        start()
    }

    /// After an unexpected end: tries again, closes, or leaves the message up.
    private func handleUnexpectedEnd() {
        switch onDisconnect {
        case .ask:
            break
        case .close:
            wantsClose = true
        case .reconnect:
            guard let wait = ReconnectPolicy.delay(attempt: reconnectAttempt) else { return }
            reconnectAttempt += 1
            reconnectTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self else { return }
                self.restart()
            }
        }
    }

    /// An automatic reconnect is waiting.
    public var reconnectPending: Bool { reconnectTask != nil }

    public func end() {
        reconnectTask?.cancel()
        reconnectTask = nil
        saveSnapshot()
        session?.end()
    }

    public func reconnect() { session?.reconnect() }

    /// Streams at `p` (and remembers it for this host).
    public func setQuality(_ p: FHQualityPreset) {
        quality = p
        MacPreferences.setQuality(p, hostID: host.deviceID)
        session?.setQuality(p)
    }

    // MARK: displays and files

    /// Shows display `id` of the host instead (from `displays`).
    public func selectDisplay(_ id: UInt32) {
        guard id != currentDisplayID else { return }
        currentDisplayID = id
        session?.selectDisplay(id)
    }

    /// Whether the host lets this client change its display's resolution.
    public var canChangeResolution: Bool { hostFeatures.resolution && !resolutionModes.isEmpty }

    /// Runs the host's display at `choice` (and remembers it for this host). `.host`
    /// puts the Mac's own resolution back.
    public func setResolution(_ choice: ResolutionChoice) {
        resolution = choice
        choice.save(hostID: host.deviceID)
        sentResolution = nil
        applyResolution(userChose: true)
        noteView()
    }

    /// Tells the session's telemetry what the screen looks like (session_video).
    private func noteView() {
        guard let session, viewSize.width > 0, viewSize.height > 0 else { return }
        let choice: TelemetryResolution = switch canChangeResolution ? resolution : .host {
        case .host: .native
        case .fit: .fit
        case .mode: .mode
        }
        let px = nativePixels
        session.noteView(SessionViewNote(widthPt: viewSize.width, heightPt: viewSize.height, scale: viewScale,
                                         resolution: choice, displayWidthPx: Int(px.width), displayHeightPx: Int(px.height)))
    }

    /// The mode "Fit" would pick right now, for the menu.
    public var fitMode: FHDisplayMode? { ResolutionChoice.bestFit(resolutionModes, for: viewSize, scale: viewScale) }

    /// `userChose`: the person just picked it. "The Mac's Own" is then always sent, even
    /// if the host says nothing is changed: the host may have lost track of a display that
    /// came back under a new ID, and the restore does nothing on a host with nothing to undo.
    private func applyResolution(userChose: Bool = false) {
        guard hostFeatures.resolution, !resolutionModes.isEmpty, let session else { return }
        let want = resolution.wanted(from: resolutionModes, fit: viewSize, scale: viewScale)
        let key = "\(currentDisplayID):\(want.map { ResolutionChoice($0).stored } ?? "host")"
        // Nothing to undo when the host already shows its own resolution.
        if want == nil && !resolutionChanged && !userChose { sentResolution = (key, Date()); return }
        // Already asked: again only if the host lost it (it restarted) and not too often.
        if let sent = sentResolution, sent.key == key {
            if want != nil && resolutionChanged { return }
            if Date().timeIntervalSince(sent.at) < 10 { return }
        }
        sentResolution = (key, Date())
        session.setResolution(want ?? FHDisplayMode())
    }

    /// Whether the host lets this client hide its screen (HostFeatures.privacy_screen).
    public var canHideScreen: Bool { hostFeatures.privacyScreen }

    /// What covers the host's own screen right now.
    public var privacyScreen: FHPrivacyScreen { hostStatus.privacyScreen }

    /// Covers the host's own screen in `mode` (and remembers it for this host); `.off`
    /// uncovers it.
    public func setPrivacyScreen(_ mode: FHPrivacyScreen) {
        privacyChoice = mode
        PrivacyChoice.save(mode, hostID: host.deviceID)
        sentPrivacy = nil
        applyPrivacy()
    }

    private func applyPrivacy() {
        guard hostFeatures.privacyScreen, let session else { return }
        // Nothing to undo on a host that shows nothing; nothing to repeat.
        if privacyChoice == .off && hostStatus.privacyScreen == .off && sentPrivacy == nil { return }
        guard sentPrivacy != privacyChoice else { return }
        sentPrivacy = privacyChoice
        session.send(Channel.privacyScreen(privacyChoice))
    }

    /// Sends files to the host's Downloads folder.
    public func sendFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        transferStatus = TransferStatus(text: "Sending…", fraction: 0)
        session?.sendFiles(urls)
    }

    /// Sends what is copied on this device: an image to the host's clipboard, or text.
    public func sendClipboard() {
        switch LocalPasteboard.read() {
        case .image(let data, let mime):
            transferStatus = TransferStatus(text: "Sending the copied image…", fraction: 0)
            session?.sendClipboard(data, name: "Clipboard.png", mimeType: mime)
        case .text(let text):
            guard ChannelLimits.clipboardFits(text) else {
                return show(TransferStatus(text: "The copied text is too long to send (over 240 KB).", isError: true))
            }
            send([Channel.clipboard(text)])
            Telemetry.feature(.clipboardSync)
            show(TransferStatus(text: "Copied text is on the Mac's clipboard"))
        case .nothing:
            show(TransferStatus(text: "Nothing is copied on this device.", isError: true))
        }
    }

    /// Types copied text into the Mac's focused app, line by line with Return between (the
    /// iPhone's Paste key). Works where the Mac's clipboard can't help, like a terminal the
    /// user is in or a field that blocks ⌘V. Sticky modifiers don't apply.
    public func paste(_ text: String) {
        guard !text.isEmpty else { return }
        guard let messages = Channel.paste(text) else {
            return show(TransferStatus(text: "The copied text is too long to type (over 64 KB).", isError: true))
        }
        send(messages)
    }

    /// Fetches what is copied on the host: files are saved here, an image or text goes
    /// on this device's clipboard.
    public func getFromHost() {
        awaitingHostClipboard = true
        transferStatus = TransferStatus(text: "Asking the Mac…", fraction: 0)
        session?.requestHostClipboard()
    }

    public func cancelTransfers() {
        session?.cancelTransfers()
        show(TransferStatus(text: "Cancelled"))
    }

    public func dismissTransferStatus() { transferStatus = nil }

    /// "Get What's Copied on the Mac" is waiting for its answer.
    private var awaitingHostClipboard = false
    private var statusClear: Task<Void, Never>?
    /// Shows a result, cleared after a few seconds unless something newer replaced it.
    private func show(_ status: TransferStatus) {
        transferStatus = status
        statusClear?.cancel()
        statusClear = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(status.isError ? 6 : 4))
            guard !Task.isCancelled, self?.transferStatus == status else { return }
            self?.transferStatus = nil
        }
    }

    func handleFileEvent(_ e: FileTransferEvent) {
        func of(_ index: Int, _ count: Int) -> String { count > 1 ? " (\(index + 1) of \(count))" : "" }
        switch e {
        case .progress(let p):
            statusClear?.cancel()
            let verb = p.direction == .sending ? "Sending" : "Receiving"
            transferStatus = TransferStatus(text: "\(verb) \(p.name)\(of(p.index, p.count))", fraction: p.fraction)
        case .receivedFile(let url, let name, let index, let count):
            awaitingHostClipboard = false
            receivedFiles.append(url)
            if index == count - 1 {
                Telemetry.feature(.filesReceived)
                show(TransferStatus(text: count > 1 ? "Saved \(count) files from the Mac" : "Saved \(name)"))
            }
        case .receivedClipboard(let data, _):
            // Like text from the Mac: only the answer to "Get from Mac", or with Share
            // Clipboard on. Never because the Mac decided to replace this clipboard (S3).
            let requested = awaitingHostClipboard
            awaitingHostClipboard = false
            guard Self.acceptsHostClipboard(requested: requested, sharing: ClipboardSharing.enabled(for: host.deviceID)) else { return }
            show(LocalPasteboard.write(image: data)
                 ? TransferStatus(text: "Image from the Mac copied to this device")
                 : TransferStatus(text: "The Mac sent an image this device can't read.", isError: true))
        case .sent(let name, let index, let count):
            if index == count - 1 {
                Telemetry.feature(.filesSent)
                show(TransferStatus(text: name.hasPrefix("Clipboard.") ? "The copied image is on the Mac's clipboard"
                                    : count > 1 ? "Sent \(count) files to the Mac's Downloads" : "Sent \(name) to the Mac's Downloads"))
            }
        case .failed(let name, let reason, _, _):
            show(TransferStatus(text: "\(name): \(reason)", isError: true))
        case .notice(let text):
            awaitingHostClipboard = false
            show(TransferStatus(text: text, isError: true))
        }
    }

    /// Whether something the Mac sent for this device's clipboard (text or an image) is
    /// put there: it was asked for just now, or the user shares clipboards.
    nonisolated static func acceptsHostClipboard(requested: Bool, sharing: Bool) -> Bool { requested || sharing }

    // MARK: viewport

    public func layout(viewSize: CGSize, backingScale: CGFloat) {
        let fitBefore = fitMode
        self.viewSize = viewSize
        if backingScale > 0 { viewScale = backingScale }
        if resolution == .fit, fitMode != fitBefore {
            refitTask?.cancel()
            refitTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.refitDelay))
                guard !Task.isCancelled else { return }
                self?.applyResolution()
            }
        }
        noteView()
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

    /// How long the view keeps a new size before Fit asks for another resolution.
    nonisolated static let refitDelay: Double = 1

    func applyViewport() {
        viewport = interpreter.viewport
        if viewport.zoom > 1.01, !zoomReported {
            zoomReported = true
            Telemetry.feature(.zoomUsed)
        }
        videoView.setTransform(viewport.ndcTransform)
        updateZoomDetail()
    }

    /// The current display's own pixels (DisplayList), for zoom detail.
    private var nativePixels: CGSize {
        guard let d = displays.first(where: { $0.displayID == currentDisplayID }) else { return .zero }
        return CGSize(width: CGFloat(d.widthPx), height: CGFloat(d.heightPx))
    }

    private func updateZoomDetail() {
        zoomDetail.update(viewport, native: nativePixels)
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

    /// Types the Mac's password into its lock screen, then Return (the Unlock button,
    /// shown while `hostStatus.screenLocked`). Only while the Mac says it is locked, checked
    /// here, at the moment of sending (after Face ID, after the prompt): otherwise the
    /// password would be typed into whatever has the focus there. A Mac with
    /// `HostFeatures.unlock` gets one Unlock message and checks its lock screen itself;
    /// an older one gets the keystrokes, on this check alone. The password isn't kept or
    /// logged here. Returns false if nothing was sent.
    @discardableResult
    public func unlock(password: String) -> Bool {
        guard let messages = Self.unlockMessages(password: password, locked: hostStatus.screenLocked,
                                                 hostTypesUnlock: hostFeatures.unlock) else { return false }
        send(messages)
        return true
    }

    /// What to send for Unlock, or nil for nothing (not locked, empty, or too long for an
    /// Unlock message).
    nonisolated static func unlockMessages(password: String, locked: Bool, hostTypesUnlock: Bool) -> [FHChannelMessage]? {
        guard locked, !password.isEmpty else { return nil }
        if hostTypesUnlock { return Channel.unlockMessage(password: password).map { [$0] } }
        return Channel.unlock(password: password)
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
            SessionMetricsLog.record("first_frame", ["ms": ms.rounded(), "host_id": host.deviceID])
        }
        if let ms = t.lastRecoveryMs, ms != lastRecoveryMs {
            var f: [String: Any] = ["ms": ms.rounded(), "host_id": host.deviceID]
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
            reconnectAttempt = 0
            reconnectTask = nil
            refreshTimings()
        case .reconnecting: display = .reconnecting
        case .ended(let r):
            saveSnapshot()
            SessionMetricsLog.record("end", ["reason": "\(r)", "host_id": host.deviceID])
            display = .ended(Self.describe(r, message: session?.endMessage ?? ""))
            onEnded?()
            if ReconnectPolicy.isUnexpected(r) { handleUnexpectedEnd() }
        case .failed(let s):
            saveSnapshot()
            SessionMetricsLog.record("failed", ["message": SessionMetricsLog.withoutName(s, of: host.name), "host_id": host.deviceID])
            display = .failed(s)
            handleUnexpectedEnd()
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
        case .hostFeatures(let f)?:
            hostFeatures = f
            MacPreferences.noteHostFeatures(f, hostID: host.deviceID)
            if !f.resolution { resolutionModes = []; resolutionChanged = false }
            applyResolution()
            if !f.privacyScreen { sentPrivacy = nil }
            applyPrivacy()
            zoomDetail.available = f.viewport
            updateZoomDetail()
        case .displayList(let l)?:
            displays = l.displays
            currentDisplayID = l.currentDisplayID
            resolutionModes = l.modes
            resolutionChanged = l.resolutionChanged
            applyResolution()
            updateZoomDetail()
            noteView()
        case .display(let d)?:
            currentDisplayID = d.displayID
        case .viewportApplied(let a)?:
            zoomDetail.applied(a)
        case .clipboard(let c)?:
            // The answer to "Get from Mac", or text just copied on the Mac (shared clipboard,
            // which this device asked for when the session started and may have turned off since).
            let requested = awaitingHostClipboard
            awaitingHostClipboard = false
            guard Self.acceptsHostClipboard(requested: requested, sharing: ClipboardSharing.enabled(for: host.deviceID)) else { return }
            LocalPasteboard.write(text: c.text)
            show(TransferStatus(text: requested ? "Text from the Mac copied to this device" : "Copied on the Mac: paste it here too"))
        default:
            break
        }
    }

    /// `message`: the host's own words for an error end (`SessionEnd.message`).
    static func describe(_ r: FHEndReason, message: String = "") -> String {
        if r == .error, !message.isEmpty { return "Session ended: \(message)" }
        return switch r {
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

    nonisolated public func client(_ session: ClientSession, fileEvent event: FileTransferEvent) {
        MainActor.assumeIsolated { self.handleFileEvent(event) }
    }

    nonisolated public func client(_ session: ClientSession, didUpdate stats: SessionStats) {
        MainActor.assumeIsolated {
            self.stats = stats
            self.logStats(stats)
        }
    }
}
