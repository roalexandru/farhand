import E2EProtocol
@testable import FarhandCore
import Foundation
import XCTest

/// Security checks and exploratory flows against the real Mac app in the test VM: the
/// host's protections as a client sees them (unpaired, revoked, paused, hostile input,
/// hostile file names, invite reuse) and situations a person runs into (a second client,
/// Farhand restarting mid-session, unusual files). Ordered; one pairing of its own.
///
/// Run with `scripts/e2e-vm.sh run --suite probe`.
final class FarhandVMProbeTests: VMTestCase {
    override class var clientName: String { "E2E probe client" }

    func farhandState() throws -> FarhandState { try agent.call(AgentAPI.Path.farhand) }

    /// The host process is still the same one (it didn't crash) and still accepts input.
    func assertHostAliveAndResponsive(_ s: ClientSession, _ rec: SessionRecorder, pid: Int32?, _ what: String) throws {
        let st = try farhandState()
        XCTAssertTrue(st.running, "Farhand still running after \(what)")
        XCTAssertEqual(st.pid, pid, "Farhand didn't restart (crash) after \(what)")
        XCTAssertEqual(rec.phase, .live, "session still live after \(what)")
        let target: TargetState = try agent.call(AgentAPI.Path.targetShow)
        try click(s, rec, at: target.pad.midX, target.pad.midY)
        try waitFor(5, "a click still lands after \(what)") {
            !(try agent.call(AgentAPI.Path.targetState) as TargetState).clicks.isEmpty
        }
    }

    // MARK: Pairing

    func test01_pairing() throws {
        try pairThroughMacUI(wrongCodeFirst: false)
    }

    /// An invite link can't be used again once a pairing has completed with it.
    func test02_inviteNotReusable() throws {
        let link: Invite = try agent.call(AgentAPI.Path.pairLink)
        let first = try PairingInvite(url: try XCTUnwrap(URL(string: link.url)))
        // Complete one pairing with it (as another device), then try the same link again.
        func attempt(_ name: String) throws -> PairingRecorder {
            let id = DeviceIdentity.generate()
            let api = APIClient(baseURL: baseURL, identity: id, deviceName: { name })
            let rec = PairingRecorder()
            let p = ClientPairing(invite: first, identity: id,
                                  trust: TrustStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("e2e-p-\(UUID()).json")),
                                  transport: SignalingClient(hostID: first.hostDeviceID, api: api), deviceName: name)
            p.delegate = rec
            p.delegateQueue = DispatchQueue(label: "e2e.p")
            p.start()
            retained.append(p)
            return rec
        }
        let a = try attempt("E2E probe second")
        let sas = try wait(15, "SAS for the first use") { () -> String? in
            if case .showCode(let c)? = a.last { return c }
            return nil
        }
        try agent.post(AgentAPI.Path.pairApprove, Code(code: sas))
        try waitFor(15, "first use paired") { if case .paired? = a.last { true } else { false } }
        try agent.post(AgentAPI.Path.pairClose)

        let b = try attempt("E2E probe reuse")
        pump(8)
        switch b.last {
        case .showCode?, .paired?: XCTFail("a used invite started a second pairing: \(String(describing: b.last))")
        default: print("E2E reused invite → \(String(describing: b.last))")
        }
        _ = try agent.call(AgentAPI.Path.revoke, Names(names: ["E2E probe second", "E2E probe reuse"]), as: Names.self)
    }
    var retained: [AnyObject] = []

    // MARK: Who may connect

    /// A device that never paired gets no session and no banner, even knowing the host's keys.
    func test03_unpairedDeviceRefused() throws {
        let p = try requirePaired()
        let stranger = DeviceIdentity.generate()
        let api = APIClient(baseURL: baseURL, identity: stranger, deviceName: { "E2E stranger" })
        let s = ClientSession(host: p.host, identity: stranger,
                              transport: SignalingClient(hostID: p.host.deviceID, api: api)) { try await api.iceConfig() }
        let rec = SessionRecorder()
        s.delegate = rec
        s.delegateQueue = DispatchQueue(label: "e2e.stranger")
        sessions.append(s)
        s.connect()
        let end = Date().addingTimeInterval(12)
        while Date() < end {
            XCTAssertNotEqual(rec.phase, .live, "an unpaired device must not get a session")
            XCTAssertFalse(try farhandState().bannerVisible, "no banner for an unpaired device")
            if case .failed? = rec.phase { break }
            pump(0.5)
        }
        XCTAssertEqual(rec.counter.frames, 0, "no video for an unpaired device")
        print("E2E unpaired → \(String(describing: rec.phase))")
    }

    /// While paused the host refuses sessions; pausing mid-session ends it.
    func test04_pauseRefusesAndEnds() throws {
        let (_, rec) = try connect()
        _ = try agent.call(AgentAPI.Path.pause, Flag(true), as: Texts.self)
        defer { _ = try? agent.call(AgentAPI.Path.pause, Flag(false), as: Texts.self) }
        try waitFor(5, "live session ended by Pause") { rec.isOver }
        if case .ended(let r)? = rec.phase { XCTAssertEqual(r, .hostPaused) }
        try waitFor(3, "banner gone") { !(try farhandState().bannerVisible) }

        let (s2, rec2) = try startSession(terminalOnly: false)
        sessions.append(s2)
        try waitFor(10, "refused while paused") { rec2.isOver }
        if case .failed(let why)? = rec2.phase { XCTAssertTrue(why.contains("paused"), why) }
        XCTAssertEqual(rec2.counter.frames, 0)
    }

    /// Terminal-only sessions show the banner too (no unattended shell).
    func test05_bannerForTerminalSession() throws {
        let (s, _) = try connect(terminalOnly: true)
        s.send(Channel.terminalOpen(cols: 80, rows: 24))
        try waitFor(5, "banner during a terminal session") { try farhandState().bannerVisible }
    }

    // MARK: Hostile input from a paired client

    /// Out-of-range and malformed values don't crash the host or break the session.
    func test06_hostileInputDoesNotCrashHost() throws {
        let (s, rec) = try connect()
        let pid = try farhandState().pid
        _ = try agent.call(AgentAPI.Path.targetShow, as: TargetState.self)
        s.send(Channel.scroll(dx: .nan, dy: .infinity, phase: .changed))
        s.send(Channel.scroll(dx: -.greatestFiniteMagnitude, dy: .greatestFiniteMagnitude, phase: .changed))
        s.send(Channel.button(FHMouseButton(rawValue: 99) ?? .left, down: true, x: 0.5, y: 0.5, clickCount: .max))
        s.send(Channel.button(.left, down: false, x: 0.5, y: 0.5, clickCount: .max))
        var m = FHChannelMessage(); var pm = FHPointerMove(); pm.x = .nan; pm.y = -.infinity; m.pointerMove = pm
        s.send(m)
        s.send(Channel.key(usage: 0xFFFF_FFFF, down: true, modifiers: 0xFFFF_FFFF))
        s.send(Channel.key(usage: 0xFFFF_FFFF, down: false, modifiers: 0))
        s.send(Channel.releaseAll)
        // Over the host's 4096-unit typing cap but under the data channel's 256 KiB message
        // limit (libwebrtc closes the channel on a bigger message, so it never reaches the host).
        s.send(Channel.text(String(repeating: "x", count: 200_000)))
        s.send(Channel.terminalInput(Data("echo should-not-run\n".utf8))) // no TerminalOpen
        s.selectDisplay(0xDEAD_BEEF)
        pump(2)
        let typed = (try agent.call(AgentAPI.Path.targetState) as TargetState).text
        XCTAssertLessThanOrEqual(typed.count, ChannelLimits.maxTextUTF16, "typing is capped on the host")
        try assertHostAliveAndResponsive(s, rec, pid: pid, "hostile input") // also clears the target
    }

    /// Received files keep only a safe last path component: no hidden files, no bidi tricks.
    func test07_hostileFileNames() throws {
        try agent.post(AgentAPI.Path.downloadsClear, Prefix(prefix: "e2e-"))
        let (s, rec) = try connect()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let names = [".e2e-hidden.txt", "e2e-ann\u{202E}fdp.app", "e2e-zero.bin", "e2e-émoji 🖐 ünï.txt"]
        var urls: [URL] = []
        for n in names {
            let u = dir.appendingPathComponent(n)
            try (n == "e2e-zero.bin" ? Data() : Data(n.utf8)).write(to: u)
            urls.append(u)
        }
        s.sendFiles(urls)
        try waitFor(20, "all files sent") {
            rec.files.filter { if case .sent = $0 { true } else { false } }.count + rec.files.filter { if case .failed = $0 { true } else { false } }.count >= names.count
        }
        let got = (try agent.call(AgentAPI.Path.downloads, Prefix(prefix: "e2e-")) as [FileInfo]).map { ($0.path as NSString).lastPathComponent }
        print("E2E received names: \(got)")
        let hidden = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "ls -a ~/Downloads | grep -c '^\\.e2e' || true"), as: ShellResult.self)
        XCTAssertEqual(hidden.output.trimmingCharacters(in: .whitespacesAndNewlines), "0", "no hidden file created")
        XCTAssertTrue(got.contains("e2e-hidden.txt"), "leading dot stripped")
        XCTAssertTrue(got.contains("e2e-annfdp.app"), "bidi override stripped")
        XCTAssertFalse(got.contains { $0.unicodeScalars.contains { $0.value == 0x202E } })
        XCTAssertTrue(got.contains("e2e-zero.bin"), "an empty file arrives")
        XCTAssertTrue(got.contains("e2e-émoji 🖐 ünï.txt"), "ordinary Unicode kept")
        try agent.post(AgentAPI.Path.downloadsClear, Prefix(prefix: "e2e-"))
    }

    // MARK: Exploratory

    /// 32 MB to the Mac arrives intact; throughput is reported.
    func test08_largeFile() throws {
        try agent.post(AgentAPI.Path.downloadsClear, Prefix(prefix: "e2e-"))
        let (s, _) = try connect()
        let name = "e2e-large-\(UUID().uuidString.prefix(6)).bin"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        var bytes = [UInt8](repeating: 0, count: 32 << 20)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = Data(bytes)
        try data.write(to: url)
        let t0 = Date()
        s.sendFiles([url])
        let got = try wait(120, "32 MB in Downloads") { () -> FileInfo? in
            (try agent.call(AgentAPI.Path.downloads, Prefix(prefix: name)) as [FileInfo]).first
        }
        let secs = Date().timeIntervalSince(t0)
        print("METRIC e2e upload_32MB_s=\(String(format: "%.1f", secs)) MBps=\(String(format: "%.1f", 32 / secs))")
        XCTAssertEqual(got.sha256, sha256Hex(data))
        try agent.post(AgentAPI.Path.downloadsClear, Prefix(prefix: "e2e-"))
    }

    /// A second session from the same device replaces the first instead of stacking.
    func test09_secondSessionReplacesFirst() throws {
        let (_, first) = try connect()
        let (_, second) = try connect()
        try waitFor(5, "first session ended") { first.isOver }
        if case .ended(let r)? = first.phase { print("E2E first session ended: \(r)") }
        XCTAssertEqual(second.phase, .live)
        XCTAssertTrue(try farhandState().bannerVisible)
    }

    /// Farhand quits mid-session: the client notices; after relaunch the pairing still
    /// holds and a new session works.
    func test10_hostRestartMidSession() throws {
        let (_, rec) = try connect()
        let t0 = Date()
        _ = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "pkill -x Farhand; true"), as: ShellResult.self)
        try waitFor(30, "client notices the host went away") {
            rec.isOver || rec.phase == .reconnecting
        }
        print("E2E host quit → client \(String(describing: rec.phase)) after \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        _ = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "open -g /Applications/Farhand.app"), as: ShellResult.self)
        try waitFor(30, "Farhand back") { try farhandState().running }
        // What a phone left on the session sees: does it come back by itself?
        let t1 = Date()
        var recovered = false
        while !recovered, Date().timeIntervalSince(t1) < 30 {
            recovered = rec.phase == .live && rec.channelsOpen
            pump(0.2)
        }
        print("E2E after relaunch: session \(recovered ? "recovered by itself" : "did not recover") (\(String(describing: rec.phase))) after \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
        if recovered, let s = sessions.last {
            // The pairing survived and the recovered session controls the Mac again. (Its
            // reconnect offers count toward the host's per-peer limit, so no second session here.)
            try assertHostAliveAndResponsive(s, rec, pid: try farhandState().pid, "host restart")
            return
        }
        for s in sessions { s.end() }
        sessions = []
        pump(3)
        let (_, rec2) = try connect()
        XCTAssertEqual(rec2.phase, .live, "the pairing survived a restart")
    }

    /// Revoke mid-session, then the same device tries again: refused.
    func test11_revokedDeviceRefused() throws {
        let (_, rec) = try connect()
        _ = try agent.call(AgentAPI.Path.revoke, Names(names: [Self.clientName]), as: Names.self)
        try waitFor(5, "session ended by revoke") { rec.isOver }
        let (s2, rec2) = try startSession(terminalOnly: false)
        sessions.append(s2)
        let end = Date().addingTimeInterval(12)
        while Date() < end, !rec2.isOver {
            XCTAssertNotEqual(rec2.phase, .live, "a revoked device must not get a session")
            pump(0.5)
        }
        XCTAssertEqual(rec2.counter.frames, 0)
        print("E2E revoked → \(String(describing: rec2.phase))")
        paired = nil
    }
}
