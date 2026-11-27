import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

@MainActor
final class FakeTerminalLink: TerminalLink {
    var onEvent: ((TerminalLinkEvent) -> Void)?
    var sent: [FHChannelMessage] = []
    var connected = false
    var ended = false

    func connect() { connected = true }
    func send(_ message: FHChannelMessage) { sent.append(message) }
    func end() { ended = true }
    func reconnect() {}

    func emit(_ e: TerminalLinkEvent) { onEvent?(e) }
    func output(_ s: String) { emit(.message(Channel.terminalOutput(Data(s.utf8)))) }
}

/// Byte piping and state for the Terminal screen, without a network.
@MainActor
final class TerminalSessionModelTests: XCTestCase {
    private var links: [FakeTerminalLink] = []

    private func model() -> TerminalSessionModel {
        TerminalSessionModel(hostName: "Studio") { [unowned self] in
            let l = FakeTerminalLink()
            self.links.append(l)
            return l
        }
    }

    func testOpensWithViewSizeOnceChannelsAreUp() {
        let m = model()
        m.resize(cols: 52, rows: 30)      // the view laid out before the session existed
        m.start()
        let link = links[0]
        XCTAssertTrue(link.connected)
        XCTAssertTrue(link.sent.isEmpty, "nothing is sent before the channels open")
        link.emit(.phase(.live))
        XCTAssertEqual(m.state, .connecting("Opening terminal…"))
        link.emit(.channelsOpen)
        XCTAssertEqual(link.sent.count, 1)
        let open = link.sent[0].terminalOpen
        XCTAssertEqual(open.cols, 52)
        XCTAssertEqual(open.rows, 30)
        XCTAssertEqual(open.term, "xterm-256color")
        link.emit(.channelsOpen)
        XCTAssertEqual(link.sent.count, 1, "opened once")
    }

    func testPipesBytesBothWays() {
        let m = model()
        var screen = Data()
        m.start()
        let link = links[0]
        link.emit(.channelsOpen)
        link.output("prompt % ")          // before the view attached: buffered
        XCTAssertEqual(m.state, .live)
        XCTAssertTrue(m.hasOutput)
        m.onOutput = { screen.append($0) }
        link.output("more")
        XCTAssertEqual(String(decoding: screen, as: UTF8.self), "prompt % more")

        m.send(text: "ls\r")
        XCTAssertEqual(link.sent.last?.terminalInput.data, Data("ls\r".utf8))
        // A big paste is split into channel-sized chunks, in order.
        let paste = Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0) })
        let before = link.sent.count
        m.send(paste)
        let chunks = link.sent[before...].map(\.terminalInput.data)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks.reduce(Data(), +), paste)

        m.resize(cols: 100, rows: 40)
        XCTAssertEqual(link.sent.last?.terminalResize.cols, 100)
        let count = link.sent.count
        m.resize(cols: 100, rows: 40)
        XCTAssertEqual(link.sent.count, count, "unchanged size isn't resent")
    }

    func testInputBeforeOpenIsDropped() {
        let m = model()
        m.start()
        m.send(text: "x")
        XCTAssertTrue(links[0].sent.isEmpty)
    }

    func testExitAndReconnect() {
        let m = model()
        var resets = 0
        m.onReset = { resets += 1 }
        m.start()
        links[0].emit(.channelsOpen)
        links[0].output("$ ")
        links[0].emit(.message(Channel.terminalExit(status: 3)))
        XCTAssertEqual(m.state, .exited("The shell exited with status 3."))
        XCTAssertTrue(links[0].ended)

        m.restart()
        XCTAssertEqual(resets, 1)
        XCTAssertEqual(links.count, 2, "a fresh session")
        XCTAssertFalse(m.hasOutput)
        links[1].emit(.channelsOpen)
        XCTAssertNotNil(links[1].sent.first?.terminalOpen)
    }

    func testRefusalAndSessionEndAreExplained() {
        let m = model()
        m.start()
        links[0].emit(.channelsOpen)
        links[0].emit(.message(Channel.terminalExit(status: -1, reason: TerminalDefaults.disabledReason)))
        XCTAssertEqual(m.state, .exited(TerminalDefaults.disabledReason))

        let m2 = model()
        m2.start()
        links[1].emit(.phase(.ended(.hotkey)))
        XCTAssertEqual(m2.state, .exited("Ended on the Mac (hotkey)"))
        // A late phase change doesn't hide why it ended.
        links[1].emit(.phase(.reconnecting))
        XCTAssertEqual(m2.state, .exited("Ended on the Mac (hotkey)"))
    }

    func testRelayedFollowsStats() {
        let m = model()
        m.start()
        var s = SessionStats()
        s.path = .relayed
        links[0].emit(.stats(s))
        XCTAssertTrue(m.relayed)
    }

    func testNoAnswerToOpenTimesOut() async throws {
        let m = model()
        m.openTimeout = 0.05
        m.start()
        links[0].emit(.channelsOpen)
        try await Task.sleep(nanoseconds: 300_000_000)
        guard case .failed(let msg) = m.state else { return XCTFail("\(m.state)") }
        XCTAssertTrue(msg.contains("Update Farhand"))
    }

    func testDescribeExit() {
        var e = FHTerminalExit()
        e.status = 0
        XCTAssertEqual(TerminalSessionModel.describe(e), "The shell exited.")
        e.status = 129
        XCTAssertEqual(TerminalSessionModel.describe(e), "The shell was hung up.")
        e.status = 137
        XCTAssertEqual(TerminalSessionModel.describe(e), "The shell was stopped by signal 9.")
    }

    func testDemoLinkEchoes() async throws {
        let m = TerminalSessionModel(hostName: "Demo") { DemoTerminalLink() }
        var screen = Data()
        m.onOutput = { screen.append($0) }
        m.start()
        for _ in 0..<100 where !m.hasOutput { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(m.hasOutput)
        m.send(text: "echo hi\r")
        XCTAssertTrue(String(decoding: screen, as: UTF8.self).contains("hi\r\n"))
        m.send(text: "exit\r")
        XCTAssertEqual(m.state, .exited("The shell exited."))
    }
}
