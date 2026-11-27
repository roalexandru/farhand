import Foundation
import XCTest
@testable import FarhandCore

/// A terminal that echoes its input, for HostService tests (the real PTY is tested in FarhandHost).
final class FakeTerminal: HostTerminal, @unchecked Sendable {
    let lock = NSLock()
    let events: HostTerminalEvents
    private(set) var written = Data()
    private(set) var sizes: [String] = []
    private(set) var terminated = false
    private(set) var pausedStates: [Bool] = []

    init(events: HostTerminalEvents) { self.events = events }

    func write(_ data: Data) {
        lock.withLock { written.append(data) }
        events.output(Data("echo:".utf8) + data)
    }
    func resize(cols: Int, rows: Int) { lock.withLock { sizes.append("\(cols)x\(rows)") } }
    func setReadingPaused(_ paused: Bool) { lock.withLock { pausedStates.append(paused) } }
    func terminate() { lock.withLock { terminated = true } }
    var isTerminated: Bool { lock.withLock { terminated } }
    var resizes: [String] { lock.withLock { sizes } }
}

final class FakeTerminalProvider: HostTerminalProvider, @unchecked Sendable {
    let lock = NSLock()
    var blocked: String?
    private(set) var opened: [(cols: Int, rows: Int, term: String, terminal: FakeTerminal)] = []

    func terminalBlockedReason() -> String? { lock.withLock { blocked } }

    func openTerminal(cols: Int, rows: Int, term: String, events: HostTerminalEvents) throws -> HostTerminal {
        let t = FakeTerminal(events: events)
        lock.withLock { opened.append((cols, rows, term, t)) }
        events.output(Data("welcome\r\n".utf8))
        return t
    }

    var last: FakeTerminal? { lock.withLock { opened.last?.terminal } }
    var count: Int { lock.withLock { opened.count } }
}

/// Terminal over a real (loopback) WebRTC session: terminal-only admission without
/// screen permissions, byte piping both ways, and teardown on every stop path.
extension LoopbackTests {
    private func terminalOutput(_ rec: ClientRecorder) -> String {
        rec.lock.withLock {
            rec.messages.compactMap { if case .terminalOutput(let o)? = $0.kind { o.data } else { nil } }
                .reduce(into: Data()) { $0.append($1) }
        }.withUnsafeBytes { String(decoding: $0, as: UTF8.self) }
    }

    private func terminalExits(_ rec: ClientRecorder) -> [FHTerminalExit] {
        rec.lock.withLock { rec.messages.compactMap { if case .terminalExit(let e)? = $0.kind { e } else { nil } } }
    }

    /// Starts a terminal-only session and opens a terminal on it.
    private func openTerminalSession(_ rig: Rig, provider: FakeTerminalProvider) {
        rig.host.terminals = provider
        rig.client.options.terminalOnly = true
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live + channels") { rig.clientRec.phase == .live && rig.clientRec.channelsAreOpen }
        rig.client.send(Channel.terminalOpen(cols: 100, rows: 30, term: "xterm-256color"))
    }

    func testTerminalOnlySessionPipesBytesWithoutCapture() throws {
        let rig = makeRig()
        // No Screen Recording / Accessibility: a screen session would be refused.
        rig.media.blocked = .permissionsMissing
        let provider = FakeTerminalProvider()
        openTerminalSession(rig, provider: provider)
        waitUntil(3, "welcome") { terminalOutput(rig.clientRec).contains("welcome") }
        XCTAssertEqual(provider.opened.first?.cols, 100)
        XCTAssertEqual(provider.opened.first?.rows, 30)
        XCTAssertEqual(provider.opened.first?.term, "xterm-256color")
        XCTAssertFalse(rig.media.capturing, "terminal-only sessions start no capture")
        XCTAssertFalse(rig.client.display.map { $0.widthPx > 0 } ?? false, "no display info without video")

        for m in Channel.terminalInputs(Data("ls -la\r".utf8)) { rig.client.send(m) }
        waitUntil(3, "echo") { terminalOutput(rig.clientRec).contains("echo:ls -la\r") }
        rig.client.send(Channel.terminalResize(cols: 120, rows: 40))
        waitUntil(3, "resize") { provider.last?.resizes == ["120x40"] }

        // Screen input is ignored in a terminal-only session.
        rig.client.send(Channel.key(usage: 0x04, down: true, modifiers: 0))
        rig.client.send(Channel.text("x"))
        rig.client.send(Channel.clipboard("secret"))
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(rig.media.inputCount, 0)

        // The shell exits: the client hears it, and the host's terminal is gone.
        provider.last?.events.exit(3, "")
        waitUntil(3, "exit") { terminalExits(rig.clientRec).first?.status == 3 }
        waitUntil(2, "host terminal cleared") { !rig.host.hasTerminalForTests }
        rig.client.end()
    }

    func testTerminalRefusedWhenTurnedOff() throws {
        let rig = makeRig()
        let provider = FakeTerminalProvider()
        provider.blocked = TerminalDefaults.disabledReason
        openTerminalSession(rig, provider: provider)
        waitUntil(3, "refusal") { !terminalExits(rig.clientRec).isEmpty }
        XCTAssertEqual(terminalExits(rig.clientRec).first?.status, -1)
        XCTAssertEqual(terminalExits(rig.clientRec).first?.reason, TerminalDefaults.disabledReason)
        XCTAssertEqual(provider.count, 0, "no shell was started")
        rig.client.end()
    }

    func testSecondOpenReplacesTerminal() throws {
        let rig = makeRig()
        let provider = FakeTerminalProvider()
        openTerminalSession(rig, provider: provider)
        waitUntil(3, "first") { provider.count == 1 }
        let first = provider.last
        rig.client.send(Channel.terminalOpen(cols: 80, rows: 24))
        waitUntil(3, "second") { provider.count == 2 }
        XCTAssertTrue(first?.isTerminated ?? false)
        rig.client.end()
    }

    func testHotkeyHangsUpTerminal() throws {
        let rig = makeRig()
        let provider = FakeTerminalProvider()
        openTerminalSession(rig, provider: provider)
        waitUntil(3, "opened") { provider.count == 1 }
        rig.host.endSessionNow(reason: .hotkey)
        XCTAssertTrue(provider.last?.isTerminated ?? false, "hung up before endSessionNow returns")
        waitUntil(2, "client ended") { rig.clientRec.phase == .ended(.hotkey) }
    }

    func testPauseAndRevokeHangUpTerminal() async throws {
        do {
            let rig = makeRig()
            let provider = FakeTerminalProvider()
            openTerminalSession(rig, provider: provider)
            waitUntil(3, "opened") { provider.count == 1 }
            rig.host.paused = true
            rig.host.endSession(reason: .hostPaused)   // what HostController does on Pause
            waitUntil(2, "paused hang-up") { provider.last?.isTerminated ?? false }
        }
        do {
            let rig = makeRig()
            let provider = FakeTerminalProvider()
            openTerminalSession(rig, provider: provider)
            waitUntil(3, "opened") { provider.count == 1 }
            try await rig.host.revoke(rig.hostTrust.all.first!.deviceID)
            waitUntil(2, "revoke hang-up") { provider.last?.isTerminated ?? false }
        }
    }

    func testClientEndHangsUpTerminal() throws {
        let rig = makeRig()
        let provider = FakeTerminalProvider()
        openTerminalSession(rig, provider: provider)
        waitUntil(3, "opened") { provider.count == 1 }
        rig.client.end()
        waitUntil(2, "hang-up") { provider.last?.isTerminated ?? false }
        waitUntil(2, "host idle") { rig.host.sessionPhase == .idle }
    }

    func testTerminalMessagesAreValidated() {
        var open = FHTerminalOpen()
        open.cols = 5000; open.rows = 0; open.term = "xterm; rm -rf /"
        var m = FHChannelMessage(); m.terminalOpen = open
        let v = ChannelValidator.validate(m)?.terminalOpen
        XCTAssertEqual(v?.cols, 80, "a zero dimension means the default size")
        XCTAssertEqual(v?.rows, 24)
        XCTAssertEqual(v?.term, TerminalDefaults.term)

        open.cols = 5000; open.rows = 2000; open.term = "xterm-kitty"
        m.terminalOpen = open
        XCTAssertEqual(ChannelValidator.validate(m)?.terminalOpen.cols, ChannelLimits.maxTerminalCells)
        XCTAssertEqual(ChannelValidator.validate(m)?.terminalOpen.term, "xterm-kitty")

        XCTAssertNil(ChannelValidator.validate(Channel.terminalInput(Data())))
        XCTAssertNil(ChannelValidator.validate(Channel.terminalInput(Data(count: ChannelLimits.maxTerminalInputBytes + 1))))
        XCTAssertNotNil(ChannelValidator.validate(Channel.terminalInput(Data("a".utf8))))
        XCTAssertNil(ChannelValidator.validate(Channel.terminalResize(cols: 0, rows: 10)))

        let chunks = Channel.terminalInputs(Data(count: 40_000))
        XCTAssertEqual(chunks.map { $0.terminalInput.data.count }, [16_384, 16_384, 7_232])
        XCTAssertTrue(Channel.terminalInputs(Data()).isEmpty)
    }
}
