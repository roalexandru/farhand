import CoreGraphics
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
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Screen Recording not granted to the test runner")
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
        let api = APIClient(baseURL: baseURL, identity: identity, deviceName: { "Headless Mac" })
        let trust = TrustStore(url: dir.appendingPathComponent("trusted-clients-\(UUID()).json"))
        let media = ScreenCaptureMedia(injector: InputInjector(sink: LoggingSink(log: log))) {
            PermissionsSnapshot(screenRecording: true, accessibility: true, launchAtLogin: false)
        }
        let host = HostService(identity: identity, trust: trust, transport: SignalingClient(hostID: identity.deviceID, api: api),
                               api: api, hostName: "Headless Mac") { try await api.iceConfig() }
        let rec = Rec(log: log)
        host.media = media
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
