import CoreGraphics
import CoreVideo
import ImageIO
import QuartzCore
import FarhandCore
import Foundation
import XCTest
@preconcurrency import WebRTC
@testable import FarhandHost

/// A headless host for driving a real client (the iOS Simulator app or a second Mac)
/// against a deployed Worker, with real ScreenCaptureKit capture. Input goes to a
/// logging sink (host.log), so the real mouse never moves. Skipped unless FARHAND_MANUAL_HOST
/// names a directory: the invite link is written to <dir>/invite.txt; to approve,
/// write the 6-digit code the client shows to <dir>/code.txt (the host never
/// reveals its own code, see HostService.approvePairing(code:)). Events go to
/// <dir>/host.log, and `touch <dir>/stop` ends it.
///   FARHAND_MANUAL_HOST=/tmp/fh FARHAND_WORKER_URL=https://farhand.pmnotes.ai/api/v1 \
///     swift test --filter ManualHostTests
/// Optional: FARHAND_DEMO_FRAME=<png> streams that image (with a cursor that follows the
/// client's pointer) instead of the real screen, for staged screenshots without exposing
/// what's on this Mac. FARHAND_HOST_NAME sets the name clients see.
final class ManualHostTests: XCTestCase {
    final class Rec: HostServiceDelegate, @unchecked Sendable {
        let log: (String) -> Void
        weak var host: HostService?
        init(log: @escaping (String) -> Void) { self.log = log }
        func hostService(_ s: HostService, sessionDidChange p: HostSessionPhase) { log("session \(p)") }
        func hostService(_ s: HostService, pairingDidChange p: HostPairingPhase) {
            log("pairing \(p)")
            if case .confirming(let pending) = p { log("pairing request from \(pending.clientName); write the client's code to code.txt") }
        }
        let lock = NSLock()
        private var _connected = false
        var connected: Bool { lock.withLock { _connected } }
        func hostService(_ s: HostService, signalingDidChange st: SignalingState) {
            log("signaling \(st)")
            if case .connected = st { lock.withLock { _connected = true } }
        }
        func hostService(_ s: HostService, rejected e: PeerMessageError, from d: String) { log("rejected \(e) from \(d)") }
    }

    /// Records injected events to host.log instead of posting them, so the real pointer
    /// never moves while a client drives this host.
    final class LoggingSink: EventSink, @unchecked Sendable {
        let log: (String) -> Void
        init(log: @escaping (String) -> Void) { self.log = log }
        func post(_ e: CGEvent) {
            switch e.type {
            case .keyDown, .keyUp:
                let code = e.getIntegerValueField(.keyboardEventKeycode)
                var len = 0; var chars = [UniChar](repeating: 0, count: 8)
                e.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &len, unicodeString: &chars)
                let text = String(utf16CodeUnits: chars, count: len)
                log("input \(e.type == .keyDown ? "keyDown" : "keyUp") code=\(code) text=\(text.debugDescription) flags=0x\(String(e.flags.rawValue, radix: 16))")
            case .scrollWheel:
                log("input scroll dy=\(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)) dx=\(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))")
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
                break  // too many to log; clicks below carry the position
            default:
                log("input type=\(e.type.rawValue) at=(\(Int(e.location.x)),\(Int(e.location.y))) clicks=\(e.getIntegerValueField(.mouseEventClickState))")
            }
        }
    }

    func testRunHeadlessHost() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dirPath = env["FARHAND_MANUAL_HOST"], let base = env["FARHAND_WORKER_URL"], let baseURL = URL(string: base) else {
            throw XCTSkip("set FARHAND_MANUAL_HOST and FARHAND_WORKER_URL to run a headless host")
        }
        let demoFrame = env["FARHAND_DEMO_FRAME"].flatMap { DemoFrameMedia(pngPath: $0) }
        if env["FARHAND_DEMO_FRAME"] != nil, demoFrame == nil { XCTFail("FARHAND_DEMO_FRAME isn't a readable image"); return }
        if demoFrame == nil {
            try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Screen Recording not granted to the test runner")
        }
        let hostName = env["FARHAND_HOST_NAME"] ?? "Headless Mac"
        signal(SIGPIPE, SIG_IGN)
        let dir = URL(fileURLWithPath: dirPath)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let logURL = dir.appendingPathComponent("host.log"), stopURL = dir.appendingPathComponent("stop")
        try? FileManager.default.removeItem(at: stopURL)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logURL)
        let t0 = Date()
        let log: (String) -> Void = { line in
            handle.write(Data(String(format: "%7.0f ms  %@\n", Date().timeIntervalSince(t0) * 1000, line).utf8))
        }

        let identity = DeviceIdentity.generate()
        let api = APIClient(baseURL: baseURL, identity: identity, deviceName: { hostName })
        let trust = TrustStore(url: dir.appendingPathComponent("trusted-clients-\(UUID()).json"))
        let media = ScreenCaptureMedia(injector: InputInjector(sink: LoggingSink(log: log))) {
            PermissionsSnapshot(screenRecording: true, accessibility: true, launchAtLogin: false)
        }
        let host = HostService(identity: identity, trust: trust, transport: SignalingClient(hostID: identity.deviceID, api: api),
                               api: api, hostName: hostName) { try await api.iceConfig() }
        let rec = Rec(log: log)
        host.media = demoFrame ?? media
        host.delegate = rec
        host.delegateQueue = DispatchQueue(label: "manual.host")
        host.apiBaseForInvites = base
        host.start()

        var opened = false
        let end = Date().addingTimeInterval(Double(env["FARHAND_MANUAL_SECONDS"] ?? "600") ?? 600)
        while Date() < end, !FileManager.default.fileExists(atPath: stopURL.path) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            if !opened, rec.connected {
                host.openPairing(ttlSeconds: 600)
                opened = true
            }
            let codeURL = dir.appendingPathComponent("code.txt")
            if case .confirming = host.pairingPhase, let code = try? String(contentsOf: codeURL, encoding: .utf8) {
                try? FileManager.default.removeItem(at: codeURL)
                log("approving with typed code")
                host.approvePairing(code: code)
            }
            if case .showingCode(let invite, _) = host.pairingPhase {
                let link = invite.url.absoluteString
                if (try? String(contentsOf: dir.appendingPathComponent("invite.txt"), encoding: .utf8)) != link {
                    try link.write(to: dir.appendingPathComponent("invite.txt"), atomically: true, encoding: .utf8)
                    log("invite written")
                }
            }
        }
        log("stopping")
        host.stop()
        try handle.close()
    }
}

/// A still image as the host's "screen", with a cursor drawn where the client points.
final class DemoFrameMedia: HostMediaProvider, @unchecked Sendable {
    private let image: CGImage
    private let lock = NSLock()
    private var cursor = CGPoint(x: 0.55, y: 0.45)
    private var source: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private var timer: DispatchSourceTimer?

    init?(pngPath: String) {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: pngPath) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        image = img
    }

    func hostingBlockedReason() -> FHRejectReason? { nil }

    func startVideo(quality: FHVideoQuality, clientIsPhone: Bool) async throws -> HostVideo {
        stopVideo()
        let factory = WebRTCEngine.factory
        let source = factory.videoSource(forScreenCast: true)
        let capturer = RTCVideoCapturer(delegate: source)
        let track = factory.videoTrack(with: source, trackId: "screen")
        lock.withLock { self.source = source; self.capturer = capturer }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "demo.capture"))
        t.schedule(deadline: .now(), repeating: 1.0 / 30)
        t.setEventHandler { [weak self] in self?.push() }
        t.resume()
        lock.withLock { timer = t }
        var d = FHDisplayInfo()
        d.widthPx = UInt32(image.width); d.heightPx = UInt32(image.height)
        d.widthPt = UInt32(image.width / 2); d.heightPt = UInt32(image.height / 2)
        return HostVideo(track: track, display: d, profile: QualityProfile(maxWidth: image.width, fps: 30, maxBitrateBps: 12_000_000))
    }

    private func push() {
        let (source, capturer, c) = lock.withLock { (self.source, self.capturer, cursor) }
        guard let source, let capturer else { return }
        let w = image.width, h = image.height
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs, &pb)
        guard let pb else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            // Arrow cursor; CG's origin is bottom-left, the protocol's is top-left.
            let s = CGFloat(h) / 1080 * 1.6
            let tip = CGPoint(x: c.x * CGFloat(w), y: (1 - c.y) * CGFloat(h))
            let pts: [CGPoint] = [(0, 0), (0, -17), (4, -13), (7, -20), (10, -19), (7, -12), (12, -12)].map {
                CGPoint(x: tip.x + $0.0 * s, y: tip.y + $0.1 * s)
            }
            ctx.addLines(between: pts); ctx.closePath()
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.setLineWidth(1.4 * s); ctx.setLineJoin(.round)
            ctx.drawPath(using: .fillStroke)
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pb), rotation: ._0, timeStampNs: Int64(CACurrentMediaTime() * 1e9))
        source.capturer(capturer, didCapture: frame)
    }

    func updateVideo(quality: FHVideoQuality, clientIsPhone: Bool) -> QualityProfile? { nil }

    func stopVideo() {
        lock.withLock { timer?.cancel(); timer = nil; source = nil; capturer = nil }
    }

    func handle(input: FHChannelMessage, options: FHSessionOptions) {
        if case .pointerMove(let m)? = input.kind {
            lock.withLock { cursor = CGPoint(x: CGFloat(min(max(m.x, 0), 1)), y: CGFloat(min(max(m.y, 0), 1))) }
        }
    }

    func releaseAllInput() {}
}
