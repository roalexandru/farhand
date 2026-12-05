import AppKit
import CoreMedia
import FarhandCore
import Foundation
import IOKit.pwr_mgt
import os
@preconcurrency import ScreenCaptureKit
@preconcurrency import WebRTC

public enum CaptureError: LocalizedError, CustomStringConvertible {
    case noDisplay
    case permissionDenied
    /// Capture stopped mid-session and couldn't be restarted.
    case stopped
    public var description: String {
        switch self {
        case .noDisplay: "The Mac's display is off or asleep and didn't wake up. Wake the Mac and try again."
        case .permissionDenied: "Screen Recording permission is missing on the Mac."
        case .stopped: "Screen capture stopped on the Mac (display asleep, locked or changed) and couldn't restart. Try connecting again."
        }
    }
    public var errorDescription: String? { description }
}

/// Wakes the display for a remote session and keeps it awake while streaming.
/// ScreenCaptureKit lists no displays while the screen is asleep, so a session that
/// starts after the Mac's display-sleep timer would otherwise fail with `.noDisplay`.
enum DisplayPower {
    /// Counts as local user activity: turns a sleeping display back on.
    static func wake() {
        var id = IOPMAssertionID(0)
        if IOPMAssertionDeclareUserActivity("Farhand remote session" as CFString, kIOPMUserActiveLocal, &id) == kIOReturnSuccess {
            IOPMAssertionRelease(id)
        }
        nudgePointer()
    }

    /// Moves the pointer one point (alternately left and right): an input event, which the lock screen counts
    /// as someone being there. Declared activity alone isn't enough on macOS 27: a Mac mini
    /// whose locked external display was asleep showed black until the remote mouse moved,
    /// and its display went off ~10 s after the wake (2026-11-29). Never while a mouse
    /// button is down (it would end a drag). Needs Accessibility, like all input.
    static func nudgePointer() {
        guard !anyButtonDown(), let here = CGEvent(source: nil)?.location else { return }
        // One point left, the next time one point right: a move that returns to the same
        // spot at once doesn't wake the display (seen in the test VM, 2026-11-29).
        let step: CGFloat = nudgeLeft.withLock { left in left.toggle(); return left ? -1 : 1 }
        let to = CGPoint(x: here.x + (here.x + step < 0 ? -step : step), y: here.y)
        nudgeSource.withLock { source in
            guard let e = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                  mouseCursorPosition: to, mouseButton: .left) else { return }
            InjectedInput.mark(e)
            e.post(tap: .cghidEventTap)
        }
    }
    private static let nudgeLeft = OSAllocatedUnfairLock(initialState: false)
    /// Posted like `InputInjector`'s events: one lasting source with no local-event
    /// suppression. A fresh default source each time often didn't wake the display; a
    /// move from the injector always did (test VM, 2026-11-29).
    private static let nudgeSource = OSAllocatedUnfairLock<CGEventSource?>(uncheckedState: {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.localEventsSuppressionInterval = 0
        return s
    }())

    private static func anyButtonDown() -> Bool {
        (0..<5).contains { CGEventSource.buttonState(.combinedSessionState, button: CGMouseButton(rawValue: $0)!) }
    }

    static func screenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    /// Seconds since the last keyboard, mouse or trackpad event (local or injected).
    static func inputIdleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// A live session nudges only when nobody has used the Mac for this long, local or
    /// remote: input keeps the display on by itself, and a person at the Mac is left alone.
    static let nudgeAfterIdle: TimeInterval = 3

    static func shouldNudge(idleSeconds: TimeInterval) -> Bool { idleSeconds >= nudgeAfterIdle }

    /// Declares local user activity again, reusing `id` (0 the first time). A display
    /// woken by `wake()` is turned off again after about 10 s by the lock screen even
    /// while `keepAwake()` is held (seen on macOS 27, 2026-11-28): only user activity
    /// keeps it on, so a live session re-declares it every few seconds.
    @discardableResult
    static func declareActivity(_ id: inout IOPMAssertionID) -> Bool {
        IOPMAssertionDeclareUserActivity("Farhand remote session" as CFString, kIOPMUserActiveLocal, &id) == kIOReturnSuccess
    }

    /// How often a live session re-declares user activity (well under the ~10 s the
    /// lock screen waits before turning the display off).
    static let activityInterval: TimeInterval = 4

    /// Prevents idle display sleep until released (the remote user's input isn't local
    /// activity, so without this the screen would sleep mid-session).
    static func keepAwake() -> IOPMAssertionID? {
        var id = IOPMAssertionID(0)
        let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Farhand remote session" as CFString, &id)
        return r == kIOReturnSuccess ? id : nil
    }

    /// Polls `fetch` until it returns a value or `attempts` run out (the display takes a
    /// moment to come back after `wake()`).
    static func waitFor<T>(attempts: Int, interval: Duration, _ fetch: () async throws -> T?) async throws -> T? {
        for i in 0..<max(1, attempts) {
            if let v = try await fetch() { return v }
            if i < attempts - 1 { try await Task.sleep(for: interval) }
        }
        return nil
    }
}

/// HostMediaProvider for the Mac: ScreenCaptureKit (NV12, GPU-side scaling)
/// into a WebRTC screencast source; VideoToolbox H.264 does the encoding.
/// Static screens produce no new frames, so the last frame is re-sent at a
/// low rate to keep the encoder able to answer keyframe requests.
public final class ScreenCaptureMedia: NSObject, HostMediaProvider, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let injector: InputInjector
    public let permissions: () -> PermissionsSnapshot
    public var isPaused: () -> Bool = { false }
    /// The owner's "Allow devices to change the resolution" setting.
    public var allowResolution: () -> Bool = { true }
    /// Sends host->client messages (cursor moves by the local user).
    public var sendToClient: ((FHChannelMessage) -> Void)?
    public var onError: ((String) -> Void)?
    /// The Mac's own keyboard and mouse during a session: who was at the Mac, and the
    /// privacy screen's input lock (`blocking`).
    public let localInput: LocalInputMonitor
    /// The owner's "Put the Mac back as it was when a session ends", read when a session
    /// starts and ends. Off unless the app sets it (`DisplayStateRestorer.enabled`).
    public var restoreOnEnd: () -> Bool {
        get { restorer.enabled }
        set { restorer.enabled = newValue }
    }
    private let restorer: DisplayStateRestorer

    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "capture")
    private let captureQueue = DispatchQueue(label: "farhand.capture", qos: .userInteractive)
    private let lock = NSLock()
    private var stream: SCStream?
    private var source: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private var lastBuffer: CVPixelBuffer?
    private var lastFrameTime: CFTimeInterval = 0
    private var repeatTimer: DispatchSourceTimer?
    private var cursorTimer: DispatchSourceTimer?
    private var filterTimer: DispatchSourceTimer?
    private var filterDisplay: SCDisplay?
    private var excludedWindowIDs: Set<CGWindowID> = []
    private var filterRefreshRunning = false
    private var captureStartedAt: CFTimeInterval = 0
    private var firstFrameLogged = false
    private var lastSentCursor: CGPoint?
    private var displayID: CGDirectDisplayID = CGMainDisplayID()
    /// The display the client picked (SelectDisplay); nil = the main display. Kept for
    /// later sessions while that display stays connected (lock).
    private var preferredDisplayID: CGDirectDisplayID?
    /// The display set last sent to the client, to notice plugs and unplugs (lock).
    private var lastListSignature: [UInt32] = []
    /// The display a client switched to another resolution (SetResolution), to put back (lock).
    private var changedResolutionDisplay: CGDirectDisplayID?
    /// Display changes until then are our own resolution switch, not a fault (lock).
    private var ownReconfigUntil: CFTimeInterval = 0
    private var awakeAssertion: IOPMAssertionID?
    /// Re-declared user activity while a session is live (`DisplayPower.declareActivity`).
    private var activityTimer: DispatchSourceTimer?
    private var activityID = IOPMAssertionID(0)
    /// A capture restart is in flight (stream stopped, or the display changed).
    private var restarting = false
    private var restartBudget = CaptureRestartBudget()
    private var reconfigWork: DispatchWorkItem?
    private var reconfigRegistered = false
    private var nativePixels = (width: 0, height: 0)
    /// The session's requested quality and client kind, for a restart on another display mode.
    private var quality_ = FHVideoQuality()
    private var clientIsPhone_ = true
    /// Mac clients draw their own (zero-latency) cursor; phones need it in the video.
    private var cursorInVideo = true
    private var profile = QualityProfile(maxWidth: 1920, fps: 60, maxBitrateBps: 8_000_000)
    public private(set) var framesCaptured = 0
    /// Test hook: runs while `startVideo` is about to await `startCapture()`, the
    /// window in which a teardown can race the start.
    var willStartCapture: (() -> Void)?

    /// Farhand windows kept out of the stream: the ones showing pairing codes, and the
    /// "being controlled" pill. Everything else of ours (the menu bar menu, onboarding,
    /// Settings) stays visible, so the person in control can use Farhand itself.
    public static let privateWindowTitles: Set<String> = ["Pair a Device", "Your Macs", "Farhand session indicator", PrivacyScreenWindow.title]

    static func privateWindows(in content: SCShareableContent, pid: pid_t) -> [SCWindow] {
        content.windows.filter { w in
            w.owningApplication?.processID == pid && privateWindowTitles.contains(w.title ?? "")
        }
    }

    public init(injector: InputInjector = InputInjector(), permissions: @escaping () -> PermissionsSnapshot = { Permissions.snapshot() }) {
        self.injector = injector
        self.permissions = permissions
        let monitor = LocalInputMonitor()
        localInput = monitor
        restorer = DisplayStateRestorer(env: .system(monitor: monitor))
        super.init()
    }

    deinit {
        if reconfigRegistered {
            CGDisplayRemoveReconfigurationCallback(displayReconfigured, Unmanaged.passUnretained(self).toOpaque())
        }
    }

    // MARK: HostMediaProvider

    public func hostingBlockedReason() -> FHRejectReason? {
        if isPaused() { return .hostPaused }
        let p = permissions()
        return p.screenRecording && p.accessibility ? nil : .permissionsMissing
    }

    public func startVideo(quality: FHVideoQuality, clientIsPhone: Bool) async throws -> HostVideo {
        stopCapture()
        guard permissions().screenRecording else { throw CaptureError.permissionDenied }
        // Before the wake: how the session found the Mac, to put it back afterwards.
        restorer.sessionStarting()
        DisplayPower.wake()
        debugLog("capture: display wake requested")
        // Up to ~4 s for a sleeping display to come back and be listed.
        guard let (content, display) = try await Self.findDisplay(preferred: lock.withLock { preferredDisplayID }, attempts: 16) else { throw CaptureError.noDisplay }
        debugLog("capture: display \(display.displayID) listed")
        displayID = display.displayID
        cursorInVideo = clientIsPhone
        quality_ = quality
        clientIsPhone_ = clientIsPhone
        let mode = CGDisplayCopyDisplayMode(display.displayID)
        nativePixels = (mode?.pixelWidth ?? display.width * 2, mode?.pixelHeight ?? display.height * 2)
        profile = QualityProfile.resolve(quality, nativeWidth: nativePixels.width, clientIsPhone: clientIsPhone)
        let size = profile.outputSize(nativeWidth: nativePixels.width, nativeHeight: nativePixels.height)

        let factory = WebRTCEngine.factory
        let source = factory.videoSource(forScreenCast: true)
        source.adaptOutputFormat(toWidth: Int32(size.width), height: Int32(size.height), fps: Int32(profile.fps))
        let capturer = RTCVideoCapturer(delegate: source)
        let track = factory.videoTrack(with: source, trackId: "screen0")

        // Keep Farhand's private windows (pairing codes, the controlled pill) out of the
        // stream; refreshed every second while capturing (`refreshFilter`).
        let hidden = Self.privateWindows(in: content, pid: ProcessInfo.processInfo.processIdentifier)
        let filter = SCContentFilter(display: display, excludingWindows: hidden)
        lock.withLock {
            filterDisplay = display
            excludedWindowIDs = Set(hidden.map(\.windowID))
            captureStartedAt = CACurrentMediaTime()
            firstFrameLogged = false
            restarting = false
            restartBudget = CaptureRestartBudget()
        }
        let stream = SCStream(filter: filter, configuration: configuration(size), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)

        install(source: source, capturer: capturer, stream: stream)

        injector.displayBounds = CGDisplayBounds(display.displayID)
        willStartCapture?()
        debugLog("capture: starting SCStream")
        do {
            try await stream.startCapture()
            debugLog("capture: SCStream running")
        } catch {
            lock.withLock { if self.stream === stream { self.stream = nil; self.source = nil; self.capturer = nil } }
            throw error
        }
        // A teardown (stopVideo) may have run during the await: it saw this stream
        // already installed, cleared it and asked it to stop before capture was even
        // running. Don't leave a running SCStream (and the recording indicator) with
        // nobody holding it, and don't start timers for it.
        guard startTimers(for: stream) else {
            try? await stream.stopCapture()
            log.info("capture start superseded by a stop; stopped it again")
            throw CancellationError()
        }

        let assertion = DisplayPower.keepAwake()
        lock.withLock {
            if let old = awakeAssertion { IOPMAssertionRelease(old) }
            awakeAssertion = assertion
        }

        registerForDisplayChanges()
        log.info("capture started \(size.width)x\(size.height)@\(self.profile.fps)")
        return HostVideo(track: track, display: Self.displayInfo(display, size: size), profile: profile)
    }

    private static func displayInfo(_ display: SCDisplay, size: (width: Int, height: Int)) -> FHDisplayInfo {
        var info = FHDisplayInfo()
        info.displayID = display.displayID
        info.widthPx = UInt32(size.width)
        info.heightPx = UInt32(size.height)
        info.widthPt = UInt32(display.width)
        info.heightPt = UInt32(display.height)
        info.name = screenName(display.displayID)
        info.isMain = display.displayID == CGMainDisplayID()
        return info
    }

    private static func screenName(_ id: CGDirectDisplayID) -> String {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }?.localizedName ?? "Display"
    }

    /// Connected displays, asleep or not (capture wakes them), mirrors left out (they show
    /// another display's picture).
    static func activeDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
    }

    /// The display to capture: the preferred one if connected, else the main display.
    static func target(preferred: CGDirectDisplayID?, active: [CGDirectDisplayID], main: CGDirectDisplayID) -> CGDirectDisplayID {
        if let p = preferred, active.contains(p) { return p }
        return main
    }

    /// The target display, once ScreenCaptureKit lists it (a display that is waking up
    /// takes a moment). nil if no display appears within `attempts` x 250 ms.
    private static func findDisplay(preferred: CGDirectDisplayID?, attempts: Int) async throws -> (SCShareableContent, SCDisplay)? {
        try await DisplayPower.waitFor(attempts: attempts, interval: .milliseconds(250)) {
            () async throws -> (SCShareableContent, SCDisplay)? in
            let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let want = target(preferred: preferred, active: c.displays.map(\.displayID), main: CGMainDisplayID())
            guard let d = c.displays.first(where: { $0.displayID == want }) ?? c.displays.first else { return nil }
            return (c, d)
        }
    }

    // MARK: displays

    public func displayList() -> FHDisplayList? {
        let main = CGMainDisplayID()
        var list = FHDisplayList()
        for id in Self.activeDisplays() {
            var d = FHDisplayInfo()
            d.displayID = id
            let b = CGDisplayBounds(id)
            d.widthPt = UInt32(max(0, b.width))
            d.heightPt = UInt32(max(0, b.height))
            if let mode = CGDisplayCopyDisplayMode(id) {
                d.widthPx = UInt32(mode.pixelWidth)
                d.heightPx = UInt32(mode.pixelHeight)
            }
            d.name = Self.screenName(id)
            d.isMain = id == main
            list.displays.append(d)
        }
        // Main display first, then left to right.
        list.displays.sort { a, b in
            a.isMain != b.isMain ? a.isMain : CGDisplayBounds(a.displayID).minX < CGDisplayBounds(b.displayID).minX
        }
        list.currentDisplayID = lock.withLock { stream != nil } ? displayID : Self.target(preferred: lock.withLock { preferredDisplayID }, active: Self.activeDisplays(), main: main)
        if allowResolution() { list.modes = DisplayModes.list(list.currentDisplayID) }
        list.resolutionChanged = lock.withLock { changedResolutionDisplay } == list.currentDisplayID
        return list
    }

    // MARK: resolution

    public var allowsResolutionChange: Bool { allowResolution() }

    /// The login window's own flag for the lock screen (the same one `ioreg` shows as
    /// CGSSessionScreenIsLocked). Reading it needs no permission.
    public var screenLocked: Bool { lockState() }

    /// Reads whether the lock screen is showing (tests replace it).
    var lockState: () -> Bool = { DisplayPower.screenLocked() }

    public var canTypeUnlock: Bool { true }

    /// Unlock: typed only while the lock screen is showing, checked as it is typed.
    public func typeUnlock(password: String) {
        injector.typeUnlock(password: password, locked: lockState)
    }

    public func setResolution(_ mode: FHDisplayMode) {
        let restoreOnly = mode.widthPt == 0 || mode.heightPt == 0
        guard restoreOnly || allowResolution() else { return }
        let (id, live) = lock.withLock { (displayID, stream != nil) }
        guard live else { return }
        if restoreOnly {
            restoreResolution()
        } else {
            lock.withLock { ownReconfigUntil = CACurrentMediaTime() + 6 }
            guard DisplayModes.apply(mode, to: id) else {
                log.error("resolution \(mode.widthPt)x\(mode.heightPt) refused on display \(id)")
                return sendDisplayList(force: true)
            }
            lock.withLock { changedResolutionDisplay = id }
            // Input maps to the new size at once; capture catches up when it restarts.
            injector.displayBounds = CGDisplayBounds(id)
            Telemetry.feature(.resolutionChanged)
            log.notice("resolution set to \(mode.widthPt)x\(mode.heightPt) (hidpi \(mode.hidpi)) on display \(id)")
        }
        // Capture restarts at the new size from the reconfiguration callback and sends
        // DisplayInfo and DisplayList then; this one tells the client what was chosen now.
        sendDisplayList(force: true)
    }

    /// Puts back a resolution a client chose. Safe to call any time.
    private func restoreResolution() {
        let had = lock.withLock { () -> Bool in
            defer { changedResolutionDisplay = nil }
            guard changedResolutionDisplay != nil else { return false }
            ownReconfigUntil = CACurrentMediaTime() + 6
            return true
        }
        guard had else { return }
        DisplayModes.restore()
        if lock.withLock({ stream != nil }) { injector.displayBounds = CGDisplayBounds(displayID) }
        log.notice("resolution restored")
    }

    /// Sends the display list if the set of displays changed since the last one sent.
    private func sendDisplayList(force: Bool) {
        guard let list = displayList() else { return }
        let sig = list.displays.map(\.displayID) + [list.currentDisplayID]
        let changed = lock.withLock { () -> Bool in
            defer { lastListSignature = sig }
            return sig != lastListSignature
        }
        guard force || changed else { return }
        var m = FHChannelMessage()
        m.displayList = list
        sendToClient?(m)
    }

    public func selectDisplay(_ id: UInt32) {
        guard Self.activeDisplays().contains(id) else { return }
        if lock.withLock({ id != displayID }) { restoreResolution() }
        let restart = lock.withLock { () -> Bool in
            preferredDisplayID = id
            return stream != nil && id != displayID
        }
        guard restart else { return }
        Telemetry.feature(.displaySwitched)
        restartCapture(reason: "display \(id) selected", failed: nil, counted: false)
    }

    private func install(source: RTCVideoSource, capturer: RTCVideoCapturer, stream: SCStream) {
        lock.withLock {
            self.source = source
            self.capturer = capturer
            self.stream = stream
        }
    }

    private func configuration(_ size: (width: Int, height: Int)) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = size.width
        c.height = size.height
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(profile.fps))
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        c.colorSpaceName = CGColorSpace.sRGB
        c.showsCursor = cursorInVideo
        c.queueDepth = 5
        c.scalesToFit = true
        c.capturesAudio = false
        return c
    }

    public func updateVideo(quality: FHVideoQuality, clientIsPhone: Bool) -> QualityProfile? {
        lock.lock()
        let stream = self.stream
        lock.unlock()
        guard let stream else { return nil }
        quality_ = quality
        clientIsPhone_ = clientIsPhone
        profile = QualityProfile.resolve(quality, nativeWidth: nativePixels.width, clientIsPhone: clientIsPhone)
        let size = profile.outputSize(nativeWidth: nativePixels.width, nativeHeight: nativePixels.height)
        source?.adaptOutputFormat(toWidth: Int32(size.width), height: Int32(size.height), fps: Int32(profile.fps))
        stream.updateConfiguration(configuration(size)) { [weak self] err in
            if let err { self?.log.error("updateConfiguration: \(err.localizedDescription)") }
        }
        return profile
    }

    /// The session is over: capture stops, and the Mac goes back to how the session found
    /// it (`DisplayStateRestorer`).
    public func stopVideo() {
        stopCapture()
        restorer.sessionEnded()
    }

    private func stopCapture() {
        lock.lock()
        let stream = self.stream
        self.stream = nil
        source = nil
        capturer = nil
        lastBuffer = nil
        repeatTimer?.cancel(); repeatTimer = nil
        cursorTimer?.cancel(); cursorTimer = nil
        filterTimer?.cancel(); filterTimer = nil
        activityTimer?.cancel(); activityTimer = nil
        filterDisplay = nil
        restarting = false
        reconfigWork?.cancel(); reconfigWork = nil
        let assertion = awakeAssertion
        awakeAssertion = nil
        let activity = activityID
        activityID = 0
        lock.unlock()
        if let assertion { IOPMAssertionRelease(assertion) }
        if activity != 0 { IOPMAssertionRelease(activity) }
        if let stream { stream.stopCapture { _ in } }
        restoreResolution()
    }

    public func handle(input: FHChannelMessage, options: FHSessionOptions) {
        injector.handle(input, options: options)
    }

    public func releaseAllInput() { injector.releaseAll() }

    // MARK: SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: statusRaw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        deliver(pb)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let code = (error as NSError).code
        log.error("stream stopped (\(code, privacy: .public)): \(error.localizedDescription, privacy: .public)")
        // The display slept, the screen locked, the display was unplugged or switched:
        // restart capture instead of ending the session. Ends it only if that fails.
        let own = lock.withLock { CACurrentMediaTime() < ownReconfigUntil }
        restartCapture(reason: "stream stopped (\(code))", failed: stream, counted: !own)
    }

    // MARK: restart

    /// Restarts capture on the target display (the picked one, else the main), keeping the WebRTC source and
    /// track, so the client keeps the last frame (re-sent by the repeat timer) and
    /// carries on when new frames arrive. `failed`: the stream that stopped, or nil for
    /// a display change. Ends the session (`onError`) if the restart fails or capture
    /// keeps stopping (`CaptureRestartBudget`).
    /// `counted: false` for a display the user picked: that isn't capture trouble.
    private func restartCapture(reason: String, failed: SCStream?, counted: Bool = true) {
        enum Decision { case ignore, restart(SCStream), giveUp }
        let decision: Decision = lock.withLock {
            guard let current = stream, source != nil, !restarting else { return .ignore }
            if let failed, failed !== current { return .ignore }       // a stale stream
            guard !counted || restartBudget.allow(now: CACurrentMediaTime()) else { return .giveUp }
            restarting = true
            return .restart(current)
        }
        switch decision {
        case .ignore: return
        case .giveUp:
            log.error("capture keeps stopping; ending the session")
            onError?(CaptureError.stopped.description)
        case .restart(let old):
            log.notice("capture restarting: \(reason, privacy: .public)")
            if counted { Telemetry.error(.captureRestarted) }
            Task { [weak self] in await self?.performRestart(replacing: old, wasStopped: failed != nil) }
        }
    }

    private func performRestart(replacing old: SCStream, wasStopped: Bool) async {
        if !wasStopped { try? await old.stopCapture() }
        DisplayPower.wake()
        // Up to ~10 s: a display coming back from sleep, or a new display arrangement.
        let found = try? await Self.findDisplay(preferred: lock.withLock { preferredDisplayID }, attempts: 40)
        guard lock.withLock({ stream === old && source != nil }) else { return }   // session ended meanwhile
        guard let (content, display) = found else { return restartFailed(old, "no display") }

        let mode = CGDisplayCopyDisplayMode(display.displayID)
        nativePixels = (mode?.pixelWidth ?? display.width * 2, mode?.pixelHeight ?? display.height * 2)
        profile = QualityProfile.resolve(quality_, nativeWidth: nativePixels.width, clientIsPhone: clientIsPhone_)
        let size = profile.outputSize(nativeWidth: nativePixels.width, nativeHeight: nativePixels.height)
        let hidden = Self.privateWindows(in: content, pid: ProcessInfo.processInfo.processIdentifier)
        let next = SCStream(filter: SCContentFilter(display: display, excludingWindows: hidden),
                            configuration: configuration(size), delegate: self)
        do { try next.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue) }
        catch { return restartFailed(old, error.localizedDescription) }
        let source: RTCVideoSource? = lock.withLock {
            guard stream === old, let s = self.source else { return nil }
            stream = next
            filterDisplay = display
            excludedWindowIDs = Set(hidden.map(\.windowID))
            return s
        }
        guard let source else { return }
        source.adaptOutputFormat(toWidth: Int32(size.width), height: Int32(size.height), fps: Int32(profile.fps))
        displayID = display.displayID
        injector.displayBounds = CGDisplayBounds(display.displayID)
        do {
            try await next.startCapture()
        } catch {
            return restartFailed(next, error.localizedDescription)
        }
        guard lock.withLock({ () -> Bool in
            guard stream === next else { return false }
            restarting = false
            return true
        }) else {
            try? await next.stopCapture()     // stopped while starting
            return
        }
        log.notice("capture restarted \(size.width)x\(size.height) on display \(display.displayID)")
        var m = FHChannelMessage()
        m.display = Self.displayInfo(display, size: size)
        sendToClient?(m)
        sendDisplayList(force: true)
    }

    private func restartFailed(_ stream: SCStream, _ why: String) {
        let current = lock.withLock { () -> Bool in
            guard self.stream === stream else { return false }
            restarting = false
            return true
        }
        guard current else { return }
        log.error("capture restart failed: \(why, privacy: .public)")
        onError?(CaptureError.stopped.description)
    }

    // MARK: display changes

    /// Resolution changes, a display plugged in or out, or a new main display: the
    /// stream would keep the old size and input would land in the wrong place.
    private func registerForDisplayChanges() {
        let register = lock.withLock { () -> Bool in
            guard !reconfigRegistered else { return false }
            reconfigRegistered = true
            return true
        }
        if register {
            CGDisplayRegisterReconfigurationCallback(displayReconfigured, Unmanaged.passUnretained(self).toOpaque())
        }
    }

    /// Debounced (displays report several changes at once), then restarts capture if
    /// the main display or its size actually changed.
    fileprivate func displayConfigurationChanged() {
        let work = DispatchWorkItem { [weak self] in self?.checkDisplayChange() }
        lock.withLock {
            reconfigWork?.cancel()
            reconfigWork = work
        }
        captureQueue.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func checkDisplayChange() {
        guard lock.withLock({ stream != nil && !restarting }) else { return }
        let want = Self.target(preferred: lock.withLock { preferredDisplayID }, active: Self.activeDisplays(), main: CGMainDisplayID())
        let mode = CGDisplayCopyDisplayMode(want)
        let now = DisplayGeometry(id: want, bounds: CGDisplayBounds(want), pixelWidth: mode?.pixelWidth ?? 0)
        let was = DisplayGeometry(id: displayID, bounds: injector.displayBounds, pixelWidth: nativePixels.width)
        // A display plugged in or out elsewhere: the client's menu needs the new list.
        guard now.differs(from: was) else { return sendDisplayList(force: false) }
        let own = lock.withLock { CACurrentMediaTime() < ownReconfigUntil }
        restartCapture(reason: own ? "resolution changed" : "display changed", failed: nil, counted: !own)
    }

    private func deliver(_ pb: CVPixelBuffer) {
        lock.lock()
        guard let source, let capturer else { lock.unlock(); return }
        lastBuffer = pb
        lastFrameTime = CACurrentMediaTime()
        framesCaptured += 1
        let firstAfter: CFTimeInterval? = firstFrameLogged ? nil : lastFrameTime - captureStartedAt
        firstFrameLogged = true
        lock.unlock()
        if let firstAfter { debugLog("capture: first frame \(Int(firstAfter * 1000)) ms after start") }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pb), rotation: ._0, timeStampNs: Int64(CACurrentMediaTime() * 1_000_000_000))
        source.capturer(capturer, didCapture: frame)
    }

    // MARK: timers

    /// Starts the repeat and cursor timers if `stream` is still the current one (checked
    /// and installed under one lock, so a concurrent stopVideo can't slip in between).
    /// Returns false, starting nothing, if it was stopped meanwhile.
    private func startTimers(for stream: SCStream) -> Bool {
        // Timers are created only once the stream is known to be current: releasing a
        // dispatch source that was never resumed traps in libdispatch ("release of a
        // suspended object"), which crashed the app when a stop won the race.
        lock.withLock {
            guard self.stream === stream else { return false }
            let t = DispatchSource.makeTimerSource(queue: captureQueue)
            t.schedule(deadline: .now() + 0.2, repeating: 0.2)
            t.setEventHandler { [weak self] in self?.repeatIfIdle() }
            let c = DispatchSource.makeTimerSource(queue: .main)
            c.schedule(deadline: .now() + 0.1, repeating: 0.1)
            c.setEventHandler { [weak self] in self?.checkCursor() }
            let f = DispatchSource.makeTimerSource(queue: captureQueue)
            f.schedule(deadline: .now() + 1, repeating: 1)
            f.setEventHandler { [weak self] in self?.refreshFilter() }
            let a = DispatchSource.makeTimerSource(queue: captureQueue)
            a.schedule(deadline: .now(), repeating: DisplayPower.activityInterval)
            a.setEventHandler { [weak self] in self?.keepDisplayOn() }
            repeatTimer = t
            cursorTimer = c
            filterTimer = f
            activityTimer = a
            t.resume()
            c.resume()
            f.resume()
            a.resume()
            return true
        }
    }

    /// Keeps the display on for the person in control (see `DisplayPower.declareActivity`
    /// and `nudgePointer`).
    private func keepDisplayOn() {
        let live: Bool = lock.withLock {
            guard activityTimer != nil else { return false }
            DisplayPower.declareActivity(&activityID)
            return true
        }
        if live, DisplayPower.shouldNudge(idleSeconds: DisplayPower.inputIdleSeconds()) { DisplayPower.nudgePointer() }
    }

    /// Leaves Farhand's private windows out of a running stream now, instead of at the
    /// next one-second check: awaited before a window shows a pairing code (S2). Waits up
    /// to `timeout` for a window titled `title` to be listed (it was only just opened).
    /// Returns at once when nothing is being captured. False if a stream runs and the
    /// window couldn't be excluded: don't show the secret then.
    public func excludePrivateWindows(expecting title: String, timeout: TimeInterval = 1.5) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let pid = ProcessInfo.processInfo.processIdentifier
        while true {
            let target: (SCStream, SCDisplay)? = lock.withLock { stream.flatMap { s in filterDisplay.map { (s, $0) } } }
            guard let (stream, display) = target else { return true }
            if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
                let hidden = Self.privateWindows(in: content, pid: pid)
                if hidden.contains(where: { $0.title == title }) {
                    do {
                        try await stream.updateContentFilter(SCContentFilter(display: display, excludingWindows: hidden))
                        lock.withLock { if self.stream === stream { excludedWindowIDs = Set(hidden.map(\.windowID)) } }
                        return true
                    } catch {
                        log.error("updateContentFilter: \(error.localizedDescription)")
                    }
                }
            }
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Re-applies the private-window exclusion when those windows open or close.
    private func refreshFilter() {
        let ok: Bool = lock.withLock {
            guard stream != nil, filterDisplay != nil, !filterRefreshRunning else { return false }
            filterRefreshRunning = true
            return true
        }
        guard ok else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { self.lock.withLock { self.filterRefreshRunning = false } }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
            let hidden = Self.privateWindows(in: content, pid: ProcessInfo.processInfo.processIdentifier)
            let ids = Set(hidden.map(\.windowID))
            let target: (SCStream, SCDisplay)? = self.lock.withLock {
                guard let s = self.stream, let d = self.filterDisplay, ids != self.excludedWindowIDs else { return nil }
                self.excludedWindowIDs = ids
                return (s, d)
            }
            guard let (stream, display) = target else { return }
            do { try await stream.updateContentFilter(SCContentFilter(display: display, excludingWindows: hidden)) }
            catch { self.log.error("updateContentFilter: \(error.localizedDescription)") }
        }
    }

    /// A capture stream is running (a device is connecting or in control).
    public var hasStream: Bool { lock.withLock { stream != nil } }

    /// True while a stream or its timers exist (tests).
    var isCapturing: Bool { lock.withLock { stream != nil || repeatTimer != nil || cursorTimer != nil || filterTimer != nil || activityTimer != nil } }
    /// The live stream and whether a restart is in flight (tests).
    var currentStream: SCStream? { lock.withLock { stream } }
    var isRestarting: Bool { lock.withLock { restarting } }
    var isKeepingDisplayOn: Bool { lock.withLock { activityTimer != nil && activityID != 0 } }

    /// Re-send the last frame when the screen is static (5 fps), so a new
    /// client or a keyframe request after loss always gets a picture.
    private func repeatIfIdle() {
        lock.lock()
        let pb = lastBuffer
        let idle = CACurrentMediaTime() - lastFrameTime > 0.19
        lock.unlock()
        if idle, let pb { deliver(pb) }
    }

    /// Tell the client when the local user moved the cursor, so trackpad mode stays in sync.
    private func checkCursor() {
        guard let loc = CGEvent(source: nil)?.location else { return }
        let b = injector.displayBounds
        guard b.width > 0, b.contains(loc) else { return }
        if let inj = injector.lastInjectedPoint, hypot(inj.x - loc.x, inj.y - loc.y) < 2 { return }
        if let last = lastSentCursor, hypot(last.x - loc.x, last.y - loc.y) < 2 { return }
        lastSentCursor = loc
        var c = FHCursorPosition()
        c.x = Float((loc.x - b.minX) / b.width)
        c.y = Float((loc.y - b.minY) / b.height)
        c.visible = true
        var m = FHChannelMessage()
        m.cursor = c
        sendToClient?(m)
    }
}

private func displayReconfigured(_ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ info: UnsafeMutableRawPointer?) {
    guard let info, !flags.contains(.beginConfigurationFlag) else { return }
    Unmanaged<ScreenCaptureMedia>.fromOpaque(info).takeUnretainedValue().displayConfigurationChanged()
}

/// Which display is captured and how big it is; a change means capture must restart.
struct DisplayGeometry: Equatable {
    var id: CGDirectDisplayID
    var bounds: CGRect
    var pixelWidth: Int

    func differs(from other: DisplayGeometry) -> Bool {
        id != other.id || bounds != other.bounds || pixelWidth != other.pixelWidth
    }
}

/// Limits capture restarts: a display that keeps dropping out (or a stream that keeps
/// failing) ends the session instead of looping. At most `limit` restarts in `window` s.
struct CaptureRestartBudget {
    var limit = 3
    var window: CFTimeInterval = 60
    private(set) var recent: [CFTimeInterval] = []

    mutating func allow(now: CFTimeInterval) -> Bool {
        recent.removeAll { now - $0 >= window }
        guard recent.count < limit else { return false }
        recent.append(now)
        return true
    }
}
