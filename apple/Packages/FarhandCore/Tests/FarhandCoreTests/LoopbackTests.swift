import CoreVideo
import Foundation
import QuartzCore
@preconcurrency import WebRTC
import XCTest
@testable import FarhandCore

/// Synthetic screen: pushes NV12 frames into a WebRTC screencast source and records input.
final class FakeMedia: HostMediaProvider, @unchecked Sendable {
    let lock = NSLock()
    var inputs: [FHChannelMessage] = []
    var blocked: FHRejectReason?
    /// What `screenLocked` reports (the host polls it during a session).
    var locked = false
    var screenLocked: Bool { lock.withLock { locked } }
    /// Passwords handed to `typeUnlock` (the real provider types them only while locked).
    var unlocks: [String] = []
    var canTypeUnlock: Bool { true }
    func typeUnlock(password: String) { lock.withLock { unlocks.append(password) } }
    private var source: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private var timer: DispatchSourceTimer?
    private(set) var framesPushed = 0
    let width: Int, height: Int
    /// Simulates a slow ScreenCaptureKit start.
    var startDelay: TimeInterval = 0
    /// True while the synthetic capture is running.
    var capturing: Bool { lock.lock(); defer { lock.unlock() }; return timer != nil }

    init(width: Int = 1920, height: Int = 1080) {
        self.width = width
        self.height = height
    }

    func hostingBlockedReason() -> FHRejectReason? { blocked }

    func startVideo(quality: FHVideoQuality, clientIsPhone: Bool) async throws -> HostVideo {
        if startDelay > 0 { try await Task.sleep(nanoseconds: UInt64(startDelay * 1e9)) }
        stopVideo() // like ScreenCaptureMedia: a start replaces any running capture
        let factory = WebRTCEngine.factory
        let source = factory.videoSource(forScreenCast: true)
        let capturer = RTCVideoCapturer(delegate: source)
        let track = factory.videoTrack(with: source, trackId: "screen")
        self.source = source
        self.capturer = capturer
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "fake.capture"))
        t.schedule(deadline: .now(), repeating: 1.0 / 60)
        t.setEventHandler { [weak self] in self?.push() }
        t.resume()
        lock.withLock { timer = t }
        var d = FHDisplayInfo()
        d.widthPx = UInt32(width); d.heightPx = UInt32(height); d.widthPt = UInt32(width); d.heightPt = UInt32(height)
        return HostVideo(track: track, display: d, profile: QualityProfile(maxWidth: width, fps: 60, maxBitrateBps: 8_000_000))
    }

    /// Zoom detail: frames of this area (generation, content size) instead of the whole display.
    var area: (generation: UInt8, width: Int, height: Int)?
    var supportsViewport: Bool { true }
    /// Where ViewportApplied goes (the test wires it to the host service).
    var sendToClient: ((FHChannelMessage) -> Void)?
    func setViewport(_ request: FHSetViewport) {
        var a = FHViewportApplied()
        if request.generation != 0 {
            let w = Int(request.widthPx) & ~1, h = Int(request.heightPx) & ~1
            lock.withLock { area = (UInt8(request.generation), w, h) }
            a = request.applied(width: w, height: h)
        } else {
            lock.withLock { area = nil }
        }
        var m = FHChannelMessage()
        m.viewportApplied = a
        sendToClient?(m)
    }

    private func push() {
        guard let source, let capturer else { return }
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary] as CFDictionary
        let area = lock.withLock { self.area }
        let width = area?.width ?? self.width
        let height = area.map { $0.height + ViewportMarker.stripRows } ?? self.height
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attrs, &pb)
        guard let pb else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        let n = framesPushed
        if let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            for row in 0..<height { memset(y + row * stride, Int32((row + n * 4) & 0xFF), width) }
        }
        if let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
            memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * height / 2)
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        if let area { ViewportMarker.write(area.generation, into: pb) }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pb), rotation: ._0, timeStampNs: Int64(CACurrentMediaTime() * 1e9))
        source.capturer(capturer, didCapture: frame)
        framesPushed += 1
    }

    func updateVideo(quality: FHVideoQuality, clientIsPhone: Bool) -> QualityProfile? { nil }

    func stopVideo() {
        lock.lock()
        timer?.cancel()
        timer = nil
        lock.unlock()
        source = nil
        capturer = nil
    }

    func handle(input: FHChannelMessage, options: FHSessionOptions) {
        lock.lock(); inputs.append(input); lock.unlock()
    }

    func releaseAllInput() {}

    var selectedDisplays: [UInt32] = []
    func displayList() -> FHDisplayList? {
        var list = FHDisplayList()
        for (id, main) in [(UInt32(1), true), (UInt32(2), false)] {
            var d = FHDisplayInfo()
            d.displayID = id; d.isMain = main; d.name = main ? "Built-in" : "External"
            d.widthPt = 1512; d.heightPt = 982
            list.displays.append(d)
        }
        list.currentDisplayID = lock.withLock { selectedDisplays.last ?? 1 }
        return list
    }
    func selectDisplay(_ id: UInt32) { lock.withLock { selectedDisplays.append(id) } }

    var allowResolution = true
    var resolutions: [FHDisplayMode] = []
    var allowsResolutionChange: Bool { lock.withLock { allowResolution } }
    func setResolution(_ mode: FHDisplayMode) { lock.withLock { resolutions.append(mode) } }

    var inputCount: Int { lock.lock(); defer { lock.unlock() }; return inputs.count }
}

private extension FHSetViewport {
    func applied(width: Int, height: Int) -> FHViewportApplied {
        var a = FHViewportApplied()
        a.generation = generation; a.x = x; a.y = y; a.width = self.width; a.height = self.height
        a.widthPx = UInt32(width); a.heightPx = UInt32(height)
        return a
    }
}

final class FrameCounter: NSObject, RTCVideoRenderer, @unchecked Sendable {
    let lock = NSLock()
    var count = 0
    /// Size and zoom-detail marker of each decoded frame.
    var decoded: [(width: Int, height: Int, marker: UInt8?)] = []
    var lastFrameAt: Date?
    var size = CGSize.zero
    var onFirst: (() -> Void)?

    func setSize(_ size: CGSize) { lock.lock(); self.size = size; lock.unlock() }

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        let marker: UInt8?
        if let cv = frame.buffer as? RTCCVPixelBuffer { marker = ViewportMarker.read(cv.pixelBuffer) } else {
            let b = frame.buffer.toI420()
            marker = ViewportMarker.read(luma: b.dataY, stride: Int(b.strideY), width: Int(b.width), height: Int(b.height))
        }
        lock.lock()
        decoded.append((Int(frame.width), Int(frame.height), marker))
        count += 1
        lastFrameAt = Date()
        let first = count == 1
        lock.unlock()
        if first { onFirst?() }
    }

    var frames: Int { lock.lock(); defer { lock.unlock() }; return count }
}

final class ClientRecorder: ClientSessionDelegate, @unchecked Sendable {
    let lock = NSLock()
    var phases: [ClientPhase] = []
    var messages: [FHChannelMessage] = []
    var lastStats = SessionStats()
    let counter = FrameCounter()
    weak var session: ClientSession?
    private var track: RTCVideoTrack?

    func client(_ session: ClientSession, didChange phase: ClientPhase) { lock.lock(); phases.append(phase); lock.unlock() }
    func client(_ session: ClientSession, didReceiveVideo track: RTCVideoTrack) {
        self.track = track
        counter.onFirst = { [weak session] in session?.markFirstFrame() }
        track.add(counter)
    }
    var pongRTTms: [Double] = []
    func client(_ session: ClientSession, didReceive message: FHChannelMessage) {
        lock.lock()
        messages.append(message)
        if case .pong(let p)? = message.kind { pongRTTms.append(Double(Clock.nowUs - p.echoedSentUs) / 1000) }
        lock.unlock()
    }
    func client(_ session: ClientSession, didUpdate stats: SessionStats) { lock.lock(); lastStats = stats; lock.unlock() }
    var channelsOpened = false
    func clientChannelsDidOpen(_ session: ClientSession) { lock.lock(); channelsOpened = true; lock.unlock() }
    var fileEvents: [FileTransferEvent] = []
    func client(_ session: ClientSession, fileEvent event: FileTransferEvent) { lock.withLock { fileEvents.append(event) } }
    var events: [FileTransferEvent] { lock.withLock { fileEvents } }
    var channelsAreOpen: Bool { lock.lock(); defer { lock.unlock() }; return channelsOpened }

    var phase: ClientPhase? { lock.lock(); defer { lock.unlock() }; return phases.last }
    var pongs: [FHLatencyPong] { lock.lock(); defer { lock.unlock() }; return messages.compactMap { if case .pong(let p)? = $0.kind { p } else { nil } } }
}

final class HostRecorder: HostServiceDelegate, @unchecked Sendable {
    let lock = NSLock()
    var rejections: [PeerMessageError] = []
    var phases: [HostSessionPhase] = []
    func hostService(_ service: HostService, sessionDidChange phase: HostSessionPhase) { lock.lock(); phases.append(phase); lock.unlock() }
    func hostService(_ service: HostService, pairingDidChange phase: HostPairingPhase) {}
    func hostService(_ service: HostService, signalingDidChange state: SignalingState) {}
    func hostService(_ service: HostService, rejected error: PeerMessageError, from deviceID: String) { lock.lock(); rejections.append(error); lock.unlock() }
    var rejected: [PeerMessageError] { lock.lock(); defer { lock.unlock() }; return rejections }
}

/// Shared rig for loopback sessions (no tests of its own, so subclasses don't re-run any).
class LoopbackHarness: XCTestCase {
    override func setUp() {
        signal(SIGPIPE, SIG_IGN)
        WebRTCEngine.useLoopbackAdapter = ProcessInfo.processInfo.environment["FARHAND_LAN_TESTS"] != "1"
    }

    var lastRig: Rig?

    struct Rig {
        let room: InMemoryRoom
        let host: HostService
        let client: ClientSession
        let media: FakeMedia
        let hostRec: HostRecorder
        let clientRec: ClientRecorder
        let hostTrust: TrustStore
        var hostIdentity: DeviceIdentity?
        var clientIdentity: DeviceIdentity?
        var hostPeer: TrustedPeer?
    }

    func tempTrust() -> TrustStore {
        TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json"))
    }

    func makeRig(pairedOnHost: Bool = true, pairedOnServer: Bool = true,
                 ice: @escaping () async throws -> IceConfig = { IceConfig(servers: [], forceRelay: false) }) -> Rig {
        let hostID = DeviceIdentity.generate(), clientID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        if pairedOnServer { room.pairedClients = [clientID.deviceID] }
        let hostTrust = tempTrust(), clientTrust = tempTrust()
        let clientPeer = TrustedPeer(deviceID: clientID.deviceID, ed25519: clientID.ed25519Public, x25519: clientID.x25519Public, name: "Client", platform: FHPlatform.macos.rawValue)
        let hostPeer = TrustedPeer(deviceID: hostID.deviceID, ed25519: hostID.ed25519Public, x25519: hostID.x25519Public, name: "Host", platform: FHPlatform.macos.rawValue)
        if pairedOnHost { hostTrust.add(clientPeer) }
        clientTrust.add(hostPeer)
        let host = HostService(identity: hostID, trust: hostTrust, transport: room.endpoint(deviceID: hostID.deviceID, name: "Host"),
                               api: nil, hostName: "Host", iceProvider: ice)
        let media = ProcessInfo.processInfo.environment["FAKE_720"] == "1" ? FakeMedia(width: 1280, height: 720) : FakeMedia()
        let hostRec = HostRecorder()
        host.media = media
        host.delegate = hostRec
        host.delegateQueue = DispatchQueue(label: "host.delegate")
        host.start()
        let client = ClientSession(host: hostPeer, identity: clientID, transport: room.endpoint(deviceID: clientID.deviceID, name: "Client"), iceProvider: { IceConfig(servers: [], forceRelay: false) })
        let clientRec = ClientRecorder()
        clientRec.session = client
        client.delegate = clientRec
        client.delegateQueue = DispatchQueue(label: "client.delegate")
        let rig = Rig(room: room, host: host, client: client, media: media, hostRec: hostRec, clientRec: clientRec, hostTrust: hostTrust,
                      hostIdentity: hostID, clientIdentity: clientID, hostPeer: hostPeer)
        lastRig = rig
        return rig
    }

    func waitUntil(_ timeout: TimeInterval, _ what: String, _ cond: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if cond() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTFail("timed out waiting for \(what); client phases: \(lastRig?.clientRec.phases ?? []) host phases: \(lastRig?.hostRec.phases ?? []) rejections: \(lastRig?.hostRec.rejected ?? []) inputs: \(lastRig?.media.inputCount ?? -1) pushed: \(lastRig?.media.framesPushed ?? -1)")
    }

}

final class LoopbackTests: LoopbackHarness {
    /// Checks 2/5/7 analogs on loopback: first frame, input delivery, latency, end < 1 s.
    func testFullSessionOverLoopback() throws {
        let rig = makeRig()
        // Host needs a moment to join its room so the client sees it online.
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()

        waitUntil(3, "live first") { rig.clientRec.phase == .live }
        if ProcessInfo.processInfo.environment["FARHAND_DEBUG"] == "1" {
            for _ in 0..<3 {
                Thread.sleep(forTimeInterval: 1)
                print("[farhand] host stats: \(rig.host.lastStats)")
                print("[farhand] client stats: \(rig.clientRec.lastStats)")
            }
        }
        waitUntil(5, "first frame") { rig.clientRec.counter.frames > 0 }
        waitUntil(2, "timings") { rig.client.timings.firstFrame != nil }
        let firstFrameMs = try XCTUnwrap(rig.client.timings.firstFrameMs)
        print("METRIC loopback first_frame_ms=\(Int(firstFrameMs))")
        XCTAssertLessThan(firstFrameMs, 2000, "first frame on LAN must be < 2 s")
        waitUntil(3, "live") { rig.clientRec.phase == .live }

        // Input: unreliable move + reliable key/button reach the host provider.
        rig.client.move(x: 0.25, y: 0.75)
        rig.client.send(Channel.button(.left, down: true, x: 0.25, y: 0.75))
        rig.client.send(Channel.button(.left, down: false, x: 0.25, y: 0.75))
        rig.client.send(Channel.key(usage: 0x04, down: true, modifiers: 0))
        rig.client.send(Channel.key(usage: 0x04, down: false, modifiers: 0))
        rig.client.send(Channel.text("héllo 👋"))
        waitUntil(3, "inputs") { rig.media.inputCount >= 5 }

        // Data-channel round trip.
        for i in 1...10 { rig.client.send(Channel.ping(id: UInt64(i))); Thread.sleep(forTimeInterval: 0.02) }
        waitUntil(3, "pongs") { rig.clientRec.pongs.count >= 10 }
        let rtts = rig.clientRec.pongRTTms.sorted()
        print("METRIC loopback datachannel_rtt_ms median=\(rtts[rtts.count / 2]) max=\(rtts.last!)")
        XCTAssertLessThan(rtts[rtts.count / 2], 20)

        // Let video run, then check frame rate and resolution.
        let before = rig.clientRec.counter.frames
        Thread.sleep(forTimeInterval: 2)
        let fps = Double(rig.clientRec.counter.frames - before) / 2
        print("METRIC loopback received_fps=\(fps) size=\(rig.clientRec.counter.size)")
        XCTAssertGreaterThanOrEqual(fps, 25)
        XCTAssertEqual(rig.clientRec.counter.size.width, 1920)
        let stats = rig.clientRec.lastStats
        print("METRIC loopback stats path=\(stats.path) codec=\(stats.codec) rtt=\(stats.rttMs ?? -1) decode=\(stats.avgDecodeMs ?? -1) jitter=\(stats.jitterBufferMs ?? -1) est_latency=\(stats.estimatedLatencyMs ?? -1)")
        XCTAssertEqual(stats.path, .direct)
        // HEVC where this Mac has it (both ends are this Mac here), else H.264.
        XCTAssertTrue(stats.codec.lowercased().contains(HEVCSupport.enabled ? "h265" : "h264"), "codec was \(stats.codec)")

        // Host hotkey: stream must stop on the client within 1 s.
        let t0 = Date()
        rig.host.endSessionNow(reason: .hotkey)
        waitUntil(1, "client ended") { rig.clientRec.phase == .ended(.hotkey) }
        let endMs = Date().timeIntervalSince(t0) * 1000
        print("METRIC loopback end_to_client_ms=\(Int(endMs))")
        XCTAssertLessThan(endMs, 1000)
        let framesAtEnd = rig.clientRec.counter.frames
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertLessThanOrEqual(rig.clientRec.counter.frames - framesAtEnd, 2, "frames kept arriving after end")
        XCTAssertNil(rig.media.hostingBlockedReason())
    }

    /// Check 7: a malicious signaling server swapping the DTLS fingerprint is detected and refused.
    func testTamperedOfferIsRejectedEndToEnd() throws {
        let rig = makeRig()
        rig.room.tamper = { frame in
            guard case .relay(var r)? = frame.kind,
                  var env = try? FHSignedPeerMessage(serializedBytes: r.payload),
                  var body = try? FHPeerMessageBody(serializedBytes: env.body),
                  case .offer(var o)? = body.kind else { return frame }
            o.sdp = o.sdp.replacingOccurrences(of: "a=fingerprint:sha-256 ", with: "a=fingerprint:sha-256 00:")
            body.offer = o
            env.body = (try? body.serializedBytes()) ?? env.body
            r.payload = (try? env.serializedBytes()) ?? r.payload
            var f = frame
            f.relay = r
            return f
        }
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "host rejection") { rig.hostRec.rejected.contains(.badSignature) }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(rig.clientRec.counter.frames, 0)
        XCTAssertNotEqual(rig.clientRec.phase, .live)
        XCTAssertEqual(rig.media.inputCount, 0)
        rig.client.end()
    }

    /// Check 7: a device the host revoked can't connect, even if the server still lets it in.
    func testRevokedDeviceCannotConnect() throws {
        let rig = makeRig(pairedOnHost: false, pairedOnServer: true)
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "reject") {
            if case .failed(let m)? = rig.clientRec.phase { return m.contains("no longer paired") }
            return false
        }
        XCTAssertTrue(rig.hostRec.rejected.contains(.unknownSender))
        XCTAssertEqual(rig.clientRec.counter.frames, 0)
    }

    /// Check 7: and the server refuses it before any of that.
    func testServerRefusesUnpairedDevice() throws {
        let rig = makeRig(pairedOnHost: true, pairedOnServer: false)
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "refused") {
            if case .failed(let m)? = rig.clientRec.phase { return m.contains("isn't paired") }
            return false
        }
    }

    /// Revoking a live session ends it at once.
    func testRevokeEndsLiveSession() async throws {
        let rig = makeRig()
        try await Task.sleep(nanoseconds: 200_000_000)
        rig.client.connect()
        for _ in 0..<500 where rig.clientRec.counter.frames == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertGreaterThan(rig.clientRec.counter.frames, 0)
        let clientID = rig.hostTrust.all.first!.deviceID
        let t0 = Date()
        try await rig.host.revoke(clientID)
        for _ in 0..<100 { if case .ended? = rig.clientRec.phase { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(rig.clientRec.phase, .ended(.revoked))
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1)
    }

    /// Check 6 analog: an ICE restart on a live session recovers and frames resume; the session never tears down.
    func testIceRestartRecovers() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.counter.frames > 0 }
        rig.client.reconnect()
        waitUntil(5, "reconnecting then live") { rig.clientRec.phases.contains(.reconnecting) && rig.clientRec.phase == .live }
        let before = rig.clientRec.counter.frames
        waitUntil(3, "frames after restart") { rig.clientRec.counter.frames > before + 10 }
        if let ms = rig.client.timings.lastRecoveryMs { print("METRIC loopback ice_restart_recovery_ms=\(Int(ms))") }
        XCTAssertFalse(rig.clientRec.phases.contains { if case .ended = $0 { return true }; return false })
        rig.client.end()
    }

    /// A client that vanishes without an end (app killed, phone off) must release the
    /// host. ICE can take 30 s+ to notice, so the host watches the 1 Hz heartbeat.
    func testSilentClientReleasesHost() throws {
        let saved = HostService.livenessTimeout
        HostService.livenessTimeout = 2
        defer { HostService.livenessTimeout = saved }
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.counter.frames > 0 }
        Thread.sleep(forTimeInterval: 1.6)   // at least one heartbeat reaches the host
        if case .live = rig.host.sessionPhase {} else { XCTFail("host not live") }
        rig.client.queue.sync { rig.client.heartbeatEnabled = false }
        let t0 = Date()
        waitUntil(6, "host idle after silence") { rig.host.sessionPhase == .idle }
        print("METRIC loopback silent_client_release_s=\(String(format: "%.1f", Date().timeIntervalSince(t0)))")
        XCTAssertEqual(rig.clientRec.phase, .ended(.error), "client is told why")
        XCTAssertEqual(rig.client.endMessage, EndMessage.clientSilent)
    }

    /// An error end carries the host's reason (a capture failure, say) to the client, as
    /// one bounded line: "Session ended by an error" alone told the user nothing.
    func testErrorEndCarriesTheReason() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.counter.frames > 0 }
        rig.host.endSession(reason: .error, message: "Screen capture\nstopped\u{7}" + String(repeating: "x", count: 500))
        waitUntil(3, "client told") { rig.clientRec.phase == .ended(.error) }
        let m = rig.client.endMessage
        XCTAssertTrue(m.hasPrefix("Screen capture stopped x"), m)
        XCTAssertEqual(m.count, EndMessage.maxLength)
        XCTAssertFalse(m.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
    }

    /// Zoom detail end to end through the real encoder and decoder: SetViewport reaches the
    /// host, ViewportApplied comes back, and every frame of the area arrives with its
    /// marker readable; going back to the whole display drops the marker.
    func testZoomDetailMarkerSurvivesTheCodec() throws {
        let rig = makeRig()
        rig.media.sendToClient = { [weak host = rig.host] m in host?.sendToClient(m) }
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.counter.frames > 5 }
        func features() -> FHHostFeatures? {
            rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .hostFeatures(let f)? = $0.kind { f } else { nil } }.last }
        }
        waitUntil(2, "features") { features() != nil }
        XCTAssertTrue(features()!.viewport)

        rig.client.send(Channel.viewport(generation: 9, rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), size: (960, 540)))
        func applied() -> [FHViewportApplied] {
            rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .viewportApplied(let a)? = $0.kind { a } else { nil } } }
        }
        waitUntil(3, "applied") { applied().last?.generation == 9 }
        XCTAssertEqual(applied().last?.widthPx, 960)
        waitUntil(5, "area frames") { rig.clientRec.counter.lock.withLock { rig.clientRec.counter.decoded.filter { $0.marker == 9 }.count } >= 20 }
        let frames = rig.clientRec.counter.lock.withLock { rig.clientRec.counter.decoded }
        let areaSized = frames.filter { $0.width == 960 && $0.height == 540 + ViewportMarker.stripRows }
        XCTAssertGreaterThanOrEqual(areaSized.count, 20)
        XCTAssertTrue(areaSized.allSatisfy { $0.marker == 9 }, "every frame of the area carries its marker: \(areaSized.map(\.marker))")
        XCTAssertTrue(frames.filter { $0.width == 1920 }.allSatisfy { $0.marker == nil }, "whole frames carry none")

        rig.client.send(Channel.wholeDisplay)
        waitUntil(3, "whole applied") { applied().last?.generation == 0 }
        let before = rig.clientRec.counter.lock.withLock { rig.clientRec.counter.decoded.count }
        waitUntil(5, "whole frames") {
            rig.clientRec.counter.lock.withLock { rig.clientRec.counter.decoded.dropFirst(before).filter { $0.width == 1920 }.count } >= 10
        }
        let after = rig.clientRec.counter.lock.withLock { Array(rig.clientRec.counter.decoded.dropFirst(before)) }
        XCTAssertTrue(after.filter { $0.width == 1920 }.allSatisfy { $0.marker == nil })
        rig.client.end()
    }

    /// The lock screen: HostStatus follows it during a session, and the Unlock button's
    /// messages arrive as one character each, then Return.
    func testLockStatusReachesClientAndUnlockTypes() throws {
        let rig = makeRig()
        rig.client.connect()
        waitUntil(5, "channels") { rig.clientRec.channelsAreOpen }
        func statuses() -> [FHHostStatus] {
            rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .hostStatus(let s)? = $0.kind { s } else { nil } } }
        }
        waitUntil(2, "first status") { !statuses().isEmpty }
        XCTAssertFalse(statuses().last!.screenLocked)

        rig.media.lock.withLock { rig.media.locked = true }
        waitUntil(3, "locked status") { statuses().last?.screenLocked == true }

        let before = rig.media.lock.withLock { rig.media.inputs.count }
        for m in Channel.unlock(password: "pä5 ") { rig.client.send(m) }
        waitUntil(3, "unlock input") { rig.media.lock.withLock { rig.media.inputs.count } >= before + 6 }
        let typed = rig.media.lock.withLock { Array(rig.media.inputs[before...]) }
        XCTAssertEqual(typed.compactMap { if case .text(let t)? = $0.kind { t.text } else { nil } }, ["p", "ä", "5", " "])
        XCTAssertEqual(typed.compactMap { if case .key(let k)? = $0.kind { "\(k.usage):\(k.down)" } else { nil } }, ["40:true", "40:false"])

        rig.media.lock.withLock { rig.media.locked = false }
        waitUntil(3, "unlocked status") { statuses().last?.screenLocked == false }
        XCTAssertEqual(statuses().count, 3, "a status goes out only when it changes")
        rig.client.end()
    }

    /// Two connection attempts closer than the host's 1 s minimum (coming back from the
    /// background did this): the host refuses the second as busy, and the client tries
    /// again instead of failing with "That Mac is busy." (9 such failures, 2026-12-09).
    func testBusyHostIsRetried() throws {
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "first live") { rig.clientRec.phase == .live }
        let second = ClientSession(host: rig.hostPeer!, identity: rig.clientIdentity!,
                                   transport: rig.room.endpoint(deviceID: rig.clientIdentity!.deviceID, name: "Client"),
                                   iceProvider: { IceConfig(servers: [], forceRelay: false) })
        let rec = ClientRecorder()
        rec.session = second
        second.delegate = rec
        second.delegateQueue = DispatchQueue(label: "second.delegate")
        second.connect()
        waitUntil(8, "second live after the busy retry") { rec.phase == .live }
        XCTAssertFalse(rec.phases.contains { if case .failed = $0 { return true }; return false }, "\(rec.phases)")
        second.end()
    }

    /// iOS names every iPhone "iPhone": the owner names it in Settings, and the Mac
    /// takes the new name from the next session's signed offer.
    func testHostTakesTheClientsNewName() throws {
        defer { UserDefaults.standard.removeObject(forKey: DeviceName.key) }
        DeviceName.set("Alex's  iPhone\u{202E}")
        let rig = makeRig()
        let id = rig.clientIdentity!.deviceID
        XCTAssertNotEqual(rig.host.trust.peer(id)?.name, "Alex's iPhone")
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "live") { rig.clientRec.phase == .live }
        XCTAssertEqual(rig.host.trust.peer(id)?.name, "Alex's iPhone", "sanitized and saved")
        rig.client.end()
    }

    func testDeviceNameFallsBackToTheSystemName() {
        let d = UserDefaults(suiteName: "DeviceNameTests-\(UUID().uuidString)")!
        DeviceName.registerSystemName("iPhone", defaults: d)
        XCTAssertEqual(DeviceName.current(d), "iPhone")
        DeviceName.set("  Work Phone ", defaults: d)
        XCTAssertEqual(DeviceName.current(d), "Work Phone")
        XCTAssertEqual(DeviceName.chosen(d), "Work Phone")
        DeviceName.set("   ", defaults: d)
        XCTAssertEqual(DeviceName.current(d), "iPhone")
        XCTAssertNil(DeviceName.chosen(d), "never sent: the Mac keeps the name it paired with")
    }

    func testBusyRejectSaysWhy() {
        var r = FHSessionReject()
        r.reason = .busy
        XCTAssertEqual(ClientSession.describe(r), "That Mac is busy.")
        r.message = "Too many connection attempts. Try again in a minute."
        XCTAssertEqual(ClientSession.describe(r), r.message)
        XCTAssertEqual(ClientSession.errorCode(r), .hostBusy)
    }

    func testPausedHostRejects() throws {
        let rig = makeRig()
        rig.host.paused = true
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(3, "paused reject") {
            if case .failed(let m)? = rig.clientRec.phase { return m.contains("paused") }
            return false
        }
    }
}
