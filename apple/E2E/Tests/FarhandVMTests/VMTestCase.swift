import E2EProtocol
@testable import FarhandCore
import CoreGraphics
import Foundation
import ImageIO
import XCTest

/// Shared setup and helpers for the VM end-to-end classes (FarhandVMTests,
/// FarhandVMProbeTests). Skipped unless FARHAND_E2E_AGENT and FARHAND_WORKER_URL are set.
class VMTestCase: XCTestCase {
    /// The device name this class's client pairs as (revoked by name before pairing).
    class var clientName: String { "E2E Mac client" }

    /// Shared across one class's ordered tests: set by its first test.
    struct Paired {
        let identity: DeviceIdentity
        let api: APIClient
        let host: TrustedPeer
    }
    nonisolated(unsafe) private static var pairedByClass: [String: Paired] = [:]
    var paired: Paired? {
        get { Self.pairedByClass[String(describing: type(of: self))] }
        set { Self.pairedByClass[String(describing: type(of: self))] = newValue }
    }

    var agent: Agent!
    var baseURL: URL!
    var sessions: [ClientSession] = []

    override func setUpWithError() throws {
        guard let a = Agent.fromEnvironment, let w = ProcessInfo.processInfo.environment["FARHAND_WORKER_URL"],
              let u = URL(string: w) else {
            throw XCTSkip("set FARHAND_E2E_AGENT and FARHAND_WORKER_URL (scripts/e2e-vm.sh run)")
        }
        signal(SIGPIPE, SIG_IGN)
        WebRTCEngine.useLoopbackAdapter = false
        agent = a
        baseURL = u
        continueAfterFailure = false
        let h: Health = try agent.call(AgentAPI.Path.health)
        XCTAssertTrue(h.axTrusted, "the agent needs Accessibility in the VM")
        XCTAssertTrue(h.postEventAllowed, "the agent needs Post Event in the VM")
    }

    override func tearDown() {
        guard !sessions.isEmpty else { return }
        for s in sessions { s.end() }
        sessions = []
        // The host takes one session at a time: let this one finish before the next test.
        let end = Date().addingTimeInterval(4)
        while Date() < end, (try? agent?.call(AgentAPI.Path.farhand, as: FarhandState.self).bannerVisible) == true { pump(0.1) }
        pump(0.5)
    }

    // MARK: Helpers

    /// Mean brightness (0–255) of the VM's screen right now, from a VNC screenshot.
    func vmScreenBrightness() throws -> Double {
        let dir = ProcessInfo.processInfo.environment["FARHAND_VM_DIR"] ?? "/Volumes/BotDisk/FarhandVM"
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("farhand-vm-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "\(dir)/vm.sh")
        p.arguments = ["shot", png.path]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(png as CFURL, nil), "vm.sh shot wrote no image")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = 64, h = 36
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ctx = try XCTUnwrap(CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count)
    }

    /// Sends input to the VM over VNC (`vm.sh vnc …`): it reaches the Mac as its own
    /// keyboard and mouse, like someone sitting at it.
    func vmVNC(_ args: [String]) throws {
        let dir = ProcessInfo.processInfo.environment["FARHAND_VM_DIR"] ?? "/Volumes/BotDisk/FarhandVM"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "\(dir)/vm.sh")
        p.arguments = ["vnc"] + args
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
    }

    func pump(_ t: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(t)) }

    @discardableResult
    func wait<T>(_ t: TimeInterval, _ what: String, _ body: () throws -> T?) throws -> T {
        let end = Date().addingTimeInterval(t)
        repeat {
            if let v = try body() { return v }
            pump(0.05)
        } while Date() < end
        XCTFail("timed out after \(t) s: \(what)")
        throw XCTSkip("stopping after timeout: \(what)")
    }

    func waitFor(_ t: TimeInterval, _ what: String, _ cond: () throws -> Bool) throws {
        try wait(t, what) { try cond() ? true : nil }
    }

    func requirePaired() throws -> Paired {
        guard let p = paired else { throw XCTSkip("needs this class's first test (pairing) to pass first") }
        return p
    }

    func runBlocking<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let box = ResultBox<T>()
        Task { do { box.set(.success(try await body())) } catch { box.set(.failure(error)) } }
        let end = Date().addingTimeInterval(15)
        while box.get() == nil, Date() < end { pump(0.01) }
        guard let r = box.get() else { throw URLError(.timedOut) }
        return try r.get()
    }

    /// Starts of new sessions (not ICE restarts), for pacing.
    nonisolated(unsafe) static var sessionStarts: [Date] = []

    /// The host accepts at most 6 new sessions per peer per 60 s (HostService
    /// sessionOfferThrottle, F-29), none within 1 s of the last, and the Worker 10 /ice calls
    /// per device per minute; both are protections, so the suite paces itself to 4 per 61 s
    /// (margin for a connect that sends a second offer), 1.5 s apart, instead of loosening them.
    /// Every session start goes through here (startSession calls it).
    func paceSessionStarts() {
        let window: TimeInterval = 61
        if let last = Self.sessionStarts.last, Date().timeIntervalSince(last) < 1.5 {
            pump(1.5 - Date().timeIntervalSince(last))
        }
        Self.sessionStarts.removeAll { Date().timeIntervalSince($0) > window }
        if Self.sessionStarts.count >= 4, let oldest = Self.sessionStarts.first {
            let wait = window - Date().timeIntervalSince(oldest)
            print("E2E pacing: waiting \(Int(wait)) s (session limits)")
            pump(wait)
            Self.sessionStarts.removeFirst()
        }
        Self.sessionStarts.append(Date())
    }

    /// Connects a session and waits for it to be usable (live, channels open, and for a
    /// screen session the first frame and the display list).
    func connect(terminalOnly: Bool = false, afterSession: FHAfterSession = .restore) throws -> (ClientSession, SessionRecorder) {
        let (s, rec) = try startSession(terminalOnly: terminalOnly, afterSession: afterSession)
        sessions.append(s)
        try waitUsable(s, rec, terminalOnly: terminalOnly)
        return (s, rec)
    }

    /// One screen session shared by tests 02–07 (kept across them; ended by test08).
    nonisolated(unsafe) static var shared: (ClientSession, SessionRecorder)?

    func sharedSession() throws -> (ClientSession, SessionRecorder) {
        if let sh = Self.shared, sh.1.phase == .live { return sh }
        Self.shared?.0.end()
        let sh = try startSession(terminalOnly: false)
        Self.shared = sh
        try waitUsable(sh.0, sh.1, terminalOnly: false)
        return sh
    }

    func endShared() {
        guard let sh = Self.shared else { return }
        Self.shared = nil
        sh.0.end()
        let end = Date().addingTimeInterval(4)
        while Date() < end, (try? agent.call(AgentAPI.Path.farhand, as: FarhandState.self).bannerVisible) == true { pump(0.1) }
    }

    override class func tearDown() {
        shared?.0.end()
        shared = nil
        super.tearDown()
    }

    func waitUsable(_ s: ClientSession, _ rec: SessionRecorder, terminalOnly: Bool) throws {
        try waitFor(15, "session live") {
            if case .failed(let why)? = rec.phase { XCTFail("session failed: \(why)"); throw XCTSkip(why) }
            return rec.phase == .live && rec.channelsOpen
        }
        if !terminalOnly {
            try waitFor(10, "first frame") { rec.counter.frames > 0 }
            try waitFor(5, "display list") { rec.displayList != nil }
        }
        try waitFor(5, "host features") { rec.features != nil }
    }

    func startSession(terminalOnly: Bool, afterSession: FHAfterSession = .restore) throws -> (ClientSession, SessionRecorder) {
        let p = try requirePaired()
        paceSessionStarts()
        let s = ClientSession(host: p.host, identity: p.identity,
                              transport: SignalingClient(hostID: p.host.deviceID, api: p.api)) { [api = p.api] in try await api.iceConfig() }
        let rec = SessionRecorder()
        s.delegate = rec
        s.delegateQueue = DispatchQueue(label: "e2e.client")
        s.options.terminalOnly = terminalOnly
        s.options.clipboardSync = !terminalOnly // like the apps (Share Clipboard on)
        s.options.afterSession = afterSession
        let incoming = FileManager.default.temporaryDirectory.appendingPathComponent("farhand-e2e-in-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        s.incomingDirectory = incoming
        s.connect()
        return (s, rec)
    }

    /// The captured display's size in points (pointer coordinates are normalized to it).
    func displaySize(_ rec: SessionRecorder) throws -> (w: Double, h: Double) {
        let list = try XCTUnwrap(rec.displayList)
        let d = try XCTUnwrap(list.displays.first { $0.displayID == list.currentDisplayID })
        return (Double(d.widthPt), Double(d.heightPt))
    }

    func click(_ s: ClientSession, _ rec: SessionRecorder, at x: Double, _ y: Double, button: FHMouseButton = .left, count: UInt32 = 1) throws {
        let size = try displaySize(rec)
        let nx = Float(x / size.w), ny = Float(y / size.h)
        s.move(x: nx, y: ny)
        pump(0.1)
        for n in 1...count {
            s.send(Channel.button(button, down: true, x: nx, y: ny, clickCount: n))
            s.send(Channel.button(button, down: false, x: nx, y: ny, clickCount: n))
            pump(0.06)
        }
    }

    func key(_ s: ClientSession, _ usage: UInt32, modifiers: UInt32 = 0) {
        s.send(Channel.key(usage: usage, down: true, modifiers: modifiers))
        s.send(Channel.key(usage: usage, down: false, modifiers: modifiers))
    }


    /// QR pairing through the real Pair a Device window as `clientName`. With
    /// `wrongCodeFirst`, a wrong code is typed first and must be refused.
    @discardableResult
    func pairThroughMacUI(wrongCodeFirst: Bool) throws -> Paired {
        _ = try agent.call(AgentAPI.Path.prompts, as: Names.self)
        let name = Self.clientName
        let revoked: Names = try agent.call(AgentAPI.Path.revoke, Names(names: [name]))
        if !revoked.names.isEmpty { print("E2E revoked leftover pairings: \(revoked.names)") }

        let t0 = Date()
        let link: Invite = try agent.call(AgentAPI.Path.pairLink)
        let invite = try PairingInvite(url: try XCTUnwrap(URL(string: link.url)))
        let identity = DeviceIdentity.generate()
        let api = APIClient(baseURL: baseURL, identity: identity, deviceName: { name })
        let trust = TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("e2e-trust-\(UUID()).json"))
        let rec = PairingRecorder()
        let pairing = ClientPairing(invite: invite, identity: identity, trust: trust,
                                    transport: SignalingClient(hostID: invite.hostDeviceID, api: api), deviceName: name)
        pairing.delegate = rec
        pairing.delegateQueue = DispatchQueue(label: "e2e.pair")
        pairing.start()
        let sas = try wait(15, "SAS on the client") { () -> String? in
            if case .showCode(let c)? = rec.last { return c }
            if case .failed(let why)? = rec.last { XCTFail("pairing failed: \(why)") }
            return nil
        }
        XCTAssertEqual(sas.count, 6)

        if wrongCodeFirst {
            let wrong = sas == "000000" ? "111111" : "000000"
            try agent.post(AgentAPI.Path.pairApprove, Code(code: wrong))
            try waitFor(5, "wrong code refused on the Mac") {
                let t: Texts = try agent.call(AgentAPI.Path.pairState)
                return t.texts.contains { $0.contains("doesn't match") }
            }
            if case .paired? = rec.last { XCTFail("a wrong code must not pair") }
        }

        try agent.post(AgentAPI.Path.pairApprove, Code(code: sas))
        let host = try wait(15, "paired") { () -> TrustedPeer? in
            if case .paired(let p)? = rec.last { return p }
            return nil
        }
        print("METRIC e2e pairing_ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        try agent.post(AgentAPI.Path.pairClose)
        XCTAssertEqual(host.deviceID, invite.hostDeviceID)
        let hosts = try runBlocking { try await api.hosts() }
        XCTAssertTrue(hosts.contains { $0.deviceID == host.deviceID && $0.online }, "the paired Mac is listed online")
        let p = Paired(identity: identity, api: api, host: host)
        paired = p
        return p
    }
}
