import CoreGraphics
import CoreVideo
import FarhandClient
import FarhandCore
import QuartzCore
import XCTest
@preconcurrency import WebRTC
@testable import FarhandHost

/// Client UI layer → ClientSession → signed WebRTC session (in-memory room) →
/// HostService → the real InputInjector, with events captured by a recording sink.
/// Covers both clients: the Mac client (absolute pointer, macOS key codes) and the
/// iPhone client (gesture interpreter, sticky modifiers, soft keyboard).
@MainActor
final class ClientToHostInputTests: XCTestCase {
    /// Host media: synthetic 1920×1080 video + the real injector.
    final class Media: HostMediaProvider, @unchecked Sendable {
        let injector: InputInjector
        private var source: RTCVideoSource?
        private var capturer: RTCVideoCapturer?
        private var timer: DispatchSourceTimer?
        init(injector: InputInjector) { self.injector = injector }
        func hostingBlockedReason() -> FHRejectReason? { nil }
        func startVideo(quality: FHVideoQuality, clientIsPhone: Bool) async throws -> HostVideo {
            let f = WebRTCEngine.factory
            let src = f.videoSource(forScreenCast: true)
            let cap = RTCVideoCapturer(delegate: src)
            source = src; capturer = cap
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "fake.cap"))
            t.schedule(deadline: .now(), repeating: 1.0 / 30)
            t.setEventHandler { [weak self] in self?.push() }
            t.resume(); timer = t
            var d = FHDisplayInfo(); d.widthPx = 1920; d.heightPx = 1080; d.widthPt = 1512; d.heightPt = 982
            return HostVideo(track: f.videoTrack(with: src, trackId: "s"), display: d, profile: QualityProfile(maxWidth: 1920, fps: 30, maxBitrateBps: 4_000_000))
        }
        private func push() {
            guard let source, let capturer else { return }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary] as CFDictionary, &pb)
            guard let pb else { return }
            source.capturer(capturer, didCapture: RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pb), rotation: ._0, timeStampNs: Int64(CACurrentMediaTime() * 1e9)))
        }
        func updateVideo(quality: FHVideoQuality, clientIsPhone: Bool) -> QualityProfile? { nil }
        // Resolution: one display with two modes; records what clients ask for.
        let resolutionLock = NSLock()
        private var asked_: [FHDisplayMode] = []
        var askedResolutions: [FHDisplayMode] { resolutionLock.withLock { asked_ } }
        var allowsResolutionChange: Bool { true }
        func displayList() -> FHDisplayList? {
            var l = FHDisplayList()
            var d = FHDisplayInfo(); d.displayID = 1; d.widthPt = 1512; d.heightPt = 982
            l.displays = [d]
            l.currentDisplayID = 1
            var a = FHDisplayMode(); a.widthPt = 1512; a.heightPt = 982; a.hidpi = true
            var b = FHDisplayMode(); b.widthPt = 1024; b.heightPt = 768; b.hidpi = true
            l.modes = [a, b]
            l.resolutionChanged = false     // as a host that lost track of the switch reports
            return l
        }
        func setResolution(_ mode: FHDisplayMode) { resolutionLock.withLock { asked_.append(mode) } }
        func stopVideo() { timer?.cancel(); timer = nil; source = nil; capturer = nil }
        func handle(input: FHChannelMessage, options: FHSessionOptions) { injector.handle(input, options: options) }
        func releaseAllInput() { injector.releaseAll() }
    }

    final class LockedSink: EventSink, @unchecked Sendable {
        let lock = NSLock()
        private var list: [CGEvent] = []
        func post(_ e: CGEvent) { lock.lock(); list.append(e); lock.unlock() }
        var events: [CGEvent] { lock.lock(); defer { lock.unlock() }; return list }
        func clear() { lock.lock(); list.removeAll(); lock.unlock() }
    }

    var sink: LockedSink!
    var host: HostService!
    var media: Media!   // HostService.media is weak
    var model: RemoteSessionModel!
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func start(platform: FHPlatform, options: FHSessionOptions = FHSessionOptions()) throws {
        signal(SIGPIPE, SIG_IGN)
        WebRTCEngine.useLoopbackAdapter = true
        let hostID = DeviceIdentity.generate(), clientID = DeviceIdentity.generate()
        let room = InMemoryRoom(hostID: hostID.deviceID)
        room.pairedClients = [clientID.deviceID]
        let tmp = FileManager.default.temporaryDirectory
        let trust = TrustStore(url: tmp.appendingPathComponent("in-\(UUID()).json"))
        trust.add(TrustedPeer(deviceID: clientID.deviceID, ed25519: clientID.ed25519Public, x25519: clientID.x25519Public, name: "Client", platform: platform.rawValue))
        sink = LockedSink()
        media = Media(injector: InputInjector(sink: sink, displayBounds: display))
        let ice: () async throws -> IceConfig = { IceConfig(servers: [], forceRelay: false) }
        host = HostService(identity: hostID, trust: trust, transport: room.endpoint(deviceID: hostID.deviceID, name: "Host"), api: nil, hostName: "Host", iceProvider: ice)
        host.media = media
        host.delegateQueue = DispatchQueue(label: "h")
        host.start()
        let hostPeer = TrustedPeer(deviceID: hostID.deviceID, ed25519: hostID.ed25519Public, x25519: hostID.x25519Public, name: "Host", platform: FHPlatform.macos.rawValue)
        model = RemoteSessionModel(host: hostPeer) {
            let s = ClientSession(host: hostPeer, identity: clientID, transport: room.endpoint(deviceID: clientID.deviceID, name: "Client"), iceProvider: ice)
            s.options = options
            return s
        }
        pump(0.2)
        model.start()
        try waitFor(8, "live + video size") { self.model.display == .live && self.model.viewport.remoteSize.width > 0 }
    }

    override func tearDown() {
        model?.end()
        host?.stop()
        pump(0.2)
    }

    func pump(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    func waitFor(_ t: TimeInterval, _ what: String, _ cond: () -> Bool) throws {
        let end = Date().addingTimeInterval(t)
        while Date() < end { if cond() { return }; pump(0.02) }
        XCTFail("timed out: \(what) (display=\(String(describing: model?.display)))")
        throw XCTSkip("timeout")
    }

    func events(_ type: CGEventType) -> [CGEvent] { sink.events.filter { $0.type == type } }

    // MARK: resolution

    /// Picking "The Mac's Own" always asks the host to restore, even when the host reports
    /// nothing changed: a host that lost track of a monitor (new display ID after a mode
    /// switch) left a user's Mac at the client's mode while the menu showed "The Mac's
    /// Own" (2026-12-08). Without a pick, nothing is sent.
    func testMacsOwnAlwaysAsksTheHostToRestore() throws {
        try start(platform: .ios)
        try waitFor(5, "modes") { !self.model.resolutionModes.isEmpty }
        pump(0.3)
        XCTAssertTrue(media.askedResolutions.isEmpty, "the Mac's own by default: nothing to send")
        model.setResolution(.host)
        try waitFor(3, "restore sent") { !self.media.askedResolutions.isEmpty }
        XCTAssertEqual(media.askedResolutions.last?.widthPt, 0, "zero size = the owner's own")
    }

    /// Fit follows the screen: when the view changes size mid-session (an iPhone Duo
    /// opened or closed, a rotation, an iPad window resized) it asks for the mode that fits
    /// the new size, once the size has settled, not on every step (2026-12-09).
    func testFitFollowsTheScreenWhenItChangesSize() throws {
        try start(platform: .ios)
        model.layout(viewSize: CGSize(width: 1024, height: 768), backingScale: 2)   // 4:3 window
        try waitFor(5, "modes") { !self.model.resolutionModes.isEmpty }
        model.setResolution(.fit)
        try waitFor(3, "first fit") { self.media.askedResolutions.last?.widthPt == 1024 }
        let asked = media.askedResolutions.count
        model.layout(viewSize: CGSize(width: 466, height: 678), backingScale: 3)    // closed Duo, upright
        pump(0.3)
        XCTAssertEqual(media.askedResolutions.count, asked, "waits for the size to settle")
        try waitFor(3, "new fit") { self.media.askedResolutions.last?.widthPt == 1512 }
        XCTAssertEqual(model.fitMode?.widthPt, 1512, "1.46:1 turned sideways is nearest 16:10")
    }

    // MARK: Mac client

    func testMacClientPointerKeysScroll() throws {
        try start(platform: .macos)
        // Window 1512×982 pt showing the 1920×1080 video letterboxed (fit).
        model.layout(viewSize: CGSize(width: 1512, height: 982), backingScale: 2)
        let rect = model.viewport.contentRect
        model.pointerMoved(toView: CGPoint(x: rect.midX, y: rect.midY))
        try waitFor(3, "move") { !events(.mouseMoved).isEmpty }
        let p = events(.mouseMoved).last!.location
        XCTAssertEqual(p.x, 756, accuracy: 1); XCTAssertEqual(p.y, 491, accuracy: 1)

        // Double click at the bottom-right quarter.
        let n = model.viewport.remotePoint(fromView: CGPoint(x: rect.minX + rect.width * 0.75, y: rect.minY + rect.height * 0.75))
        for down in [true, false] { model.send([Channel.button(.left, down: down, x: Float(n.x), y: Float(n.y), clickCount: 2)]) }
        try waitFor(3, "click") { !events(.leftMouseUp).isEmpty }
        let d = events(.leftMouseDown).last!
        XCTAssertEqual(d.getIntegerValueField(.mouseEventClickState), 2)
        XCTAssertEqual(d.location.x, 1134, accuracy: 1)

        // ⌘C typed on the Mac client keyboard (kVK codes in, kVK codes out).
        let flagsCmd: UInt = (1 << 20) | 0x08
        for (code, down, flags) in [(UInt16(0x37), true, flagsCmd), (0x08, true, flagsCmd), (0x08, false, flagsCmd), (0x37, false, UInt(0))] {
            if code == 0x37 {
                let t = KeyMapping.modifierTransition(macKeyCode: code, macFlags: flags)!
                model.send([Channel.key(usage: t.usage, down: t.down, modifiers: KeyMapping.modifiers(macFlags: flags))])
            } else {
                model.send([Channel.key(usage: KeyMapping.usage(macKeyCode: code)!, down: down, modifiers: KeyMapping.modifiers(macFlags: flags))])
            }
        }
        try waitFor(3, "keys") { events(.keyUp).count >= 1 && events(.flagsChanged).count >= 2 }
        let cDown = events(.keyDown).last!
        XCTAssertEqual(cDown.getIntegerValueField(.keyboardEventKeycode), 0x08)
        XCTAssertTrue(cDown.flags.contains(.maskCommand))
        XCTAssertFalse(events(.flagsChanged).last!.flags.contains(.maskCommand), "⌘ released")

        // Trackpad scroll on the Mac client: AppKit +deltaY (see upper) → host wheel +.
        model.send([Channel.scroll(dx: 0, dy: Float(-12), phase: .changed)])
        try waitFor(3, "scroll") { !events(.scrollWheel).isEmpty }
        XCTAssertEqual(events(.scrollWheel).last!.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 12)
    }

    func testEveryMacKeyRoundTripsToTheSameKeyOnTheHost() throws {
        try start(platform: .macos)
        let codes = HIDTable.macVKToUsage.keys.sorted().filter { !HID.isModifier(HIDTable.macVKToUsage[$0]!) && $0 != 0x39 }
        for c in codes { model.send(KeyMapping.tap(usage: KeyMapping.usage(macKeyCode: c)!)) }
        try waitFor(5, "all keys") { events(.keyUp).count >= codes.count }
        let got = events(.keyDown).map { UInt16($0.getIntegerValueField(.keyboardEventKeycode)) }
        XCTAssertEqual(got, codes, "kVK → HID → kVK is the identity for every mapped key, in order (reliable channel)")
    }

    // MARK: iPhone client

    func testIPhoneGesturesStickyModifiersAndTyping() throws {
        try start(platform: .ios)
        model.layout(viewSize: CGSize(width: 874, height: 402), backingScale: 3) // landscape phone
        model.interpreter.mode = .trackpad
        model.interpreter.setCursor(CGPoint(x: 0.5, y: 0.5))

        // One-finger tap → left click at the cursor.
        model.perform(model.interpreter.touches([CGPoint(x: 400, y: 200)], time: 0))
        model.perform(model.interpreter.end(time: 0.1))
        try waitFor(3, "tap click") { !events(.leftMouseUp).isEmpty }
        XCTAssertEqual(events(.leftMouseDown).last!.location.x, 756, accuracy: 1)

        // Two-finger tap → right click.
        model.perform(model.interpreter.touches([CGPoint(x: 300, y: 200), CGPoint(x: 380, y: 200)], time: 1))
        model.perform(model.interpreter.end(time: 1.1))
        try waitFor(3, "right click") { !events(.rightMouseUp).isEmpty }

        // Two-finger swipe up → content scrolls down (host wheel negative).
        model.perform(model.interpreter.touches([CGPoint(x: 300, y: 300), CGPoint(x: 380, y: 300)], time: 2))
        for i in 1...8 {
            let y = 300 - CGFloat(i) * 10
            model.perform(model.interpreter.touches([CGPoint(x: 300, y: y), CGPoint(x: 380, y: y)], time: 2 + Double(i) / 60))
        }
        model.perform(model.interpreter.end(time: 2.5))
        try waitFor(3, "scroll") { events(.scrollWheel).count >= 3 }
        let total = events(.scrollWheel).map { $0.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) }.reduce(0, +)
        XCTAssertLessThan(total, 0, "finger up = see lower content")

        // One-finger move → pointer moves right.
        sink.clear()
        model.perform(model.interpreter.touches([CGPoint(x: 400, y: 200)], time: 3))
        for i in 1...10 { model.perform(model.interpreter.touches([CGPoint(x: 400 + CGFloat(i) * 6, y: 200)], time: 3 + Double(i) / 60)) }
        model.perform(model.interpreter.end(time: 3.5))
        try waitFor(3, "moves") { events(.mouseMoved).count >= 5 }
        XCTAssertGreaterThan(events(.mouseMoved).last!.location.x, 756)

        // Sticky ⌘ then soft-keyboard "a" → ⌘A on the host, ⌘ released afterwards.
        sink.clear()
        model.sticky.tap(0xE3)
        model.type("a")
        try waitFor(3, "⌘A") { events(.flagsChanged).count >= 2 && !events(.keyUp).isEmpty }
        let a = events(.keyDown).last!
        XCTAssertEqual(a.getIntegerValueField(.keyboardEventKeycode), 0x00)
        XCTAssertTrue(a.flags.contains(.maskCommand))
        XCTAssertTrue(model.sticky.isEmpty)

        // Plain typing goes as Unicode text; backspace as a key.
        sink.clear()
        model.type("hé👋")
        model.tapKey(usage: 0x2A)
        try waitFor(3, "text + backspace") { events(.keyUp).count >= 2 }
        var len = 0; var buf = [UniChar](repeating: 0, count: 16)
        events(.keyDown).first!.keyboardGetUnicodeString(maxStringLength: 16, actualStringLength: &len, unicodeString: &buf)
        XCTAssertEqual(String(utf16CodeUnits: buf, count: len), "hé👋")
        XCTAssertEqual(events(.keyDown).last!.getIntegerValueField(.keyboardEventKeycode), 0x33, "backspace = kVK_Delete")
    }

    func testCtrlCmdSwapOptionFromClient() throws {
        var o = FHSessionOptions(); o.swapCtrlCmd = true
        try start(platform: .ios, options: o)
        model.tapKey(usage: 0x06, modifiers: 0x01) // Ctrl-C from a PC-style keyboard
        try waitFor(3, "keys") { !events(.keyUp).isEmpty }
        let c = events(.keyDown).last!
        XCTAssertTrue(c.flags.contains(.maskCommand)); XCTAssertFalse(c.flags.contains(.maskControl))
    }

    func testEndReleasesHeldInput() throws {
        try start(platform: .ios)
        model.send([Channel.key(usage: 0xE1, down: true, modifiers: 0x02), Channel.button(.left, down: true, x: 0.5, y: 0.5)])
        try waitFor(3, "held") { !events(.leftMouseDown).isEmpty }
        let t0 = Date()
        host.endSessionNow(reason: .hotkey)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1)
        try waitFor(3, "released") { !events(.leftMouseUp).isEmpty && events(.flagsChanged).count >= 2 }
        try waitFor(3, "client sees end") { if case .ended = self.model.display { true } else { false } }
    }
}
