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
    public var description: String {
        switch self {
        case .noDisplay: "The Mac's display is off or asleep and didn't wake up. Wake the Mac and try again."
        case .permissionDenied: "Screen Recording permission is missing on the Mac."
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
    }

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
    /// Sends host->client messages (cursor moves by the local user).
    public var sendToClient: ((FHChannelMessage) -> Void)?
    public var onError: ((String) -> Void)?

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
    private var awakeAssertion: IOPMAssertionID?
    private var nativePixels = (width: 0, height: 0)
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
    public static let privateWindowTitles: Set<String> = ["Pair a Device", "Connect", "Farhand session indicator"]

    static func privateWindows(in content: SCShareableContent, pid: pid_t) -> [SCWindow] {
        content.windows.filter { w in
            w.owningApplication?.processID == pid && privateWindowTitles.contains(w.title ?? "")
        }
    }

    public init(injector: InputInjector = InputInjector(), permissions: @escaping () -> PermissionsSnapshot = { Permissions.snapshot() }) {
        self.injector = injector
        self.permissions = permissions
    }

    // MARK: HostMediaProvider

    public func hostingBlockedReason() -> FHRejectReason? {
        if isPaused() { return .hostPaused }
        let p = permissions()
        return p.screenRecording && p.accessibility ? nil : .permissionsMissing
    }

    public func startVideo(quality: FHVideoQuality, clientIsPhone: Bool) async throws -> HostVideo {
        stopVideo()
        guard permissions().screenRecording else { throw CaptureError.permissionDenied }
        DisplayPower.wake()
        debugLog("capture: display wake requested")
        let main = CGMainDisplayID()
        // Up to ~4 s for a sleeping display to come back and be listed.
        guard let (content, display) = try await DisplayPower.waitFor(attempts: 16, interval: .milliseconds(250), {
            () async throws -> (SCShareableContent, SCDisplay)? in
            let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let d = c.displays.first(where: { $0.displayID == main }) ?? c.displays.first else { return nil }
            return (c, d)
        }) else { throw CaptureError.noDisplay }
        debugLog("capture: display \(display.displayID) listed")
        displayID = display.displayID
        cursorInVideo = clientIsPhone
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

        var info = FHDisplayInfo()
        info.displayID = display.displayID
        info.widthPx = UInt32(size.width)
        info.heightPx = UInt32(size.height)
        info.widthPt = UInt32(display.width)
        info.heightPt = UInt32(display.height)
        info.name = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID }?.localizedName ?? "Display"
        log.info("capture started \(size.width)x\(size.height)@\(self.profile.fps)")
        return HostVideo(track: track, display: info, profile: profile)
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
        profile = QualityProfile.resolve(quality, nativeWidth: nativePixels.width, clientIsPhone: clientIsPhone)
        let size = profile.outputSize(nativeWidth: nativePixels.width, nativeHeight: nativePixels.height)
        source?.adaptOutputFormat(toWidth: Int32(size.width), height: Int32(size.height), fps: Int32(profile.fps))
        stream.updateConfiguration(configuration(size)) { [weak self] err in
            if let err { self?.log.error("updateConfiguration: \(err.localizedDescription)") }
        }
        return profile
    }

    public func stopVideo() {
        lock.lock()
        let stream = self.stream
        self.stream = nil
        source = nil
        capturer = nil
        lastBuffer = nil
        repeatTimer?.cancel(); repeatTimer = nil
        cursorTimer?.cancel(); cursorTimer = nil
        filterTimer?.cancel(); filterTimer = nil
        filterDisplay = nil
        let assertion = awakeAssertion
        awakeAssertion = nil
        lock.unlock()
        if let assertion { IOPMAssertionRelease(assertion) }
        if let stream { stream.stopCapture { _ in } }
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
        log.error("stream stopped: \(error.localizedDescription)")
        onError?(error.localizedDescription)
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
            repeatTimer = t
            cursorTimer = c
            filterTimer = f
            t.resume()
            c.resume()
            f.resume()
            return true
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

    /// True while a stream or its timers exist (tests).
    var isCapturing: Bool { lock.withLock { stream != nil || repeatTimer != nil || cursorTimer != nil || filterTimer != nil } }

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
