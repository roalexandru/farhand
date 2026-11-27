import CoreGraphics
import FarhandCore
import XCTest
@preconcurrency import WebRTC
@testable import FarhandHost

/// Real ScreenCaptureKit → VideoToolbox H.264 → WebRTC → decoded frames, in one
/// process over the in-memory room. Needs Screen Recording for the test runner
/// (System Settings › Privacy & Security › Screen Recording › your terminal);
/// skipped otherwise. Input goes to a recording sink, so the real mouse never moves.
final class CaptureE2ETests: XCTestCase {
    final class Counter: NSObject, RTCVideoRenderer, ClientSessionDelegate, @unchecked Sendable {
        let lock = NSLock()
        var frames = 0
        var size = CGSize.zero
        var phase: ClientPhase = .idle
        var track: RTCVideoTrack?
        weak var session: ClientSession?
        func setSize(_ s: CGSize) { lock.lock(); size = s; lock.unlock() }
        func renderFrame(_ frame: RTCVideoFrame?) {
            guard let frame else { return }
            lock.lock(); frames += 1; size = CGSize(width: Int(frame.width), height: Int(frame.height)); lock.unlock()
            session?.markFirstFrame()
        }
        func client(_ s: ClientSession, didChange phase: ClientPhase) { lock.lock(); self.phase = phase; lock.unlock() }
        func client(_ s: ClientSession, didReceiveVideo track: RTCVideoTrack) { self.track = track; track.add(self) }
        func client(_ s: ClientSession, didReceive message: FHChannelMessage) {}
        func client(_ s: ClientSession, didUpdate stats: SessionStats) {}
        var count: Int { lock.lock(); defer { lock.unlock() }; return frames }
    }

    /// A stop that lands while startCapture() is in flight must not leave capture
    /// running with nobody holding the stream (verification follow-up to F-29).
    func testStopDuringCaptureStartLeavesNothingRunning() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Screen Recording not granted to the test runner")
        let media = ScreenCaptureMedia(injector: InputInjector(sink: RecordingSink())) {
            PermissionsSnapshot(screenRecording: true, accessibility: true, launchAtLogin: false)
        }
        media.willStartCapture = { [weak media] in media?.stopVideo() }   // teardown races the start
        do {
            _ = try await media.startVideo(quality: FHVideoQuality(), clientIsPhone: false)
            XCTFail("a superseded start must not return a stream")
        } catch is CancellationError {}
        XCTAssertFalse(media.isCapturing)
    }

    func testRealScreenCaptureSession() throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Screen Recording not granted to the test runner")
        signal(SIGPIPE, SIG_IGN)
        WebRTCEngine.useLoopbackAdapter = ProcessInfo.processInfo.environment["FARHAND_LAN_TESTS"] != "1"

        let hostID = DeviceIdentity.generate(), clientID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        room.pairedClients = [clientID.deviceID]
        let tmp = FileManager.default.temporaryDirectory
        let hostTrust = TrustStore(url: tmp.appendingPathComponent("t-\(UUID()).json"))
        hostTrust.add(TrustedPeer(deviceID: clientID.deviceID, ed25519: clientID.ed25519Public, x25519: clientID.x25519Public, name: "Client", platform: FHPlatform.macos.rawValue))
        let hostPeer = TrustedPeer(deviceID: hostID.deviceID, ed25519: hostID.ed25519Public, x25519: hostID.x25519Public, name: "Host", platform: FHPlatform.macos.rawValue)
        let ice: () async throws -> IceConfig = { IceConfig(servers: [], forceRelay: false) }

        let sink = RecordingSink()
        let media = ScreenCaptureMedia(injector: InputInjector(sink: sink)) {
            PermissionsSnapshot(screenRecording: true, accessibility: true, launchAtLogin: false)
        }
        let host = HostService(identity: hostID, trust: hostTrust, transport: room.endpoint(deviceID: hostID.deviceID, name: "Host"),
                               api: nil, hostName: "Host", iceProvider: ice)
        host.media = media
        host.delegateQueue = DispatchQueue(label: "h")
        host.start()
        Thread.sleep(forTimeInterval: 0.2)

        let client = ClientSession(host: hostPeer, identity: clientID, transport: room.endpoint(deviceID: clientID.deviceID, name: "Client"), iceProvider: ice)
        let counter = Counter()
        counter.session = client
        client.delegate = counter
        client.delegateQueue = DispatchQueue(label: "c")
        client.connect()

        let deadline = Date().addingTimeInterval(8)
        while counter.count == 0, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertGreaterThan(counter.count, 0, "no frames from real capture")
        Thread.sleep(forTimeInterval: 0.2)
        let first = try XCTUnwrap(client.timings.firstFrameMs)
        print("METRIC capture first_frame_ms=\(Int(first))")
        XCTAssertLessThan(first, 2000)

        // Real input path: click lands in the sink, mapped to the display.
        client.send(Channel.button(.left, down: true, x: 0.5, y: 0.5))
        client.send(Channel.button(.left, down: false, x: 0.5, y: 0.5))

        // Frame rate over 4 s. A static screen only yields the 5 fps keep-alive,
        // so this reports what the desktop produced; it must never stall.
        let start = counter.count
        Thread.sleep(forTimeInterval: 4)
        let fps = Double(counter.count - start) / 4
        print("METRIC capture fps=\(String(format: "%.1f", fps)) size=\(Int(counter.size.width))x\(Int(counter.size.height)) captured=\(media.framesCaptured)")
        XCTAssertGreaterThanOrEqual(fps, 4, "keep-alive frames must flow even on a static screen")
        XCTAssertGreaterThanOrEqual(counter.size.width, 1280)
        XCTAssertTrue(sink.events.contains { $0.type == .leftMouseDown })

        let t0 = Date()
        host.endSessionNow(reason: .hotkey)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1)
        client.end()
        host.stop()
    }
}
