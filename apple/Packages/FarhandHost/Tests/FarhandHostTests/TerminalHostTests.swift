import Darwin
import FarhandCore
import XCTest
@testable import FarhandHost

/// The PTY behind Terminal (README §6, Terminal): output, exit status, resize, input,
/// and that hanging up kills the shell and its jobs.
final class TerminalHostTests: XCTestCase {
    /// Collects events from a PTYProcess.
    final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private(set) var chunks = 0
        private(set) var maxChunk = 0
        private var status: Int32?
        let exited = XCTestExpectation(description: "exit")

        var events: HostTerminalEvents {
            HostTerminalEvents(output: { d in
                self.lock.withLock {
                    self.data.append(d)
                    self.chunks += 1
                    self.maxChunk = max(self.maxChunk, d.count)
                }
            }, exit: { s, _ in
                self.lock.withLock { self.status = s }
                self.exited.fulfill()
            })
        }

        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
        var exitStatus: Int32? { lock.withLock { status } }

        func wait(for needle: String, timeout: TimeInterval = 5) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end {
                if text.contains(needle) { return true }
                usleep(10_000)
            }
            return false
        }
    }

    private func sh(_ script: String, cols: Int = 80, rows: Int = 24, sink: Sink) throws -> PTYProcess {
        try PTYProcess(executable: "/bin/sh", arguments: ["sh", "-c", script],
                       environment: ["PATH=/usr/bin:/bin", "TERM=xterm-256color", "LANG=en_US.UTF-8"],
                       directory: "/tmp", cols: cols, rows: rows, events: sink.events)
    }

    private static func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    func testOutputAndExitStatus() throws {
        let sink = Sink()
        let p = try sh("echo hi; exit 3", sink: sink)
        wait(for: [sink.exited], timeout: 5)
        XCTAssertTrue(sink.text.contains("hi"), sink.text)
        XCTAssertEqual(sink.exitStatus, 3)
        _ = p
    }

    func testRunsInDirectoryWithEnvironmentAndTTY() throws {
        let sink = Sink()
        let p = try sh("pwd; echo term=$TERM; test -t 0 && echo tty=yes; exit 0", sink: sink)
        wait(for: [sink.exited], timeout: 5)
        XCTAssertTrue(sink.text.contains("/tmp") || sink.text.contains("/private/tmp"), sink.text)
        XCTAssertTrue(sink.text.contains("term=xterm-256color"), sink.text)
        XCTAssertTrue(sink.text.contains("tty=yes"), sink.text)
        XCTAssertEqual(sink.exitStatus, 0)
        _ = p
    }

    func testInitialSizeAndResize() throws {
        let sink = Sink()
        // Prints the size, then again after SIGWINCH.
        let p = try sh("stty size; trap 'stty size; exit 0' WINCH; echo ready; while :; do sleep 0.05; done", cols: 100, rows: 30, sink: sink)
        XCTAssertTrue(sink.wait(for: "ready"), sink.text)
        XCTAssertTrue(sink.text.contains("30 100"), sink.text)
        p.resize(cols: 132, rows: 43)
        wait(for: [sink.exited], timeout: 5)
        XCTAssertTrue(sink.text.contains("43 132"), sink.text)
    }

    func testInputReachesTheShell() throws {
        let sink = Sink()
        let p = try sh("read line; echo got:$line; exit 0", sink: sink)
        p.write(Data("hello\r".utf8))
        wait(for: [sink.exited], timeout: 5)
        XCTAssertTrue(sink.text.contains("got:hello"), sink.text)
    }

    func testKilledBySignalReports128PlusSignal() throws {
        let sink = Sink()
        let p = try sh("kill -TERM $$; sleep 5", sink: sink)
        wait(for: [sink.exited], timeout: 5)
        XCTAssertEqual(sink.exitStatus, 128 + SIGTERM)
        _ = p
    }

    func testLargeOutputIsChunked() throws {
        let sink = Sink()
        let p = try sh("head -c 200000 /dev/zero | tr '\\0' x; echo; echo done", sink: sink)
        wait(for: [sink.exited], timeout: 10)
        XCTAssertTrue(sink.text.contains("done"))
        XCTAssertGreaterThanOrEqual(sink.text.filter { $0 == "x" }.count, 200_000)
        XCTAssertLessThanOrEqual(sink.maxChunk, ChannelLimits.terminalChunkBytes)
        // Coalesced: far fewer messages than writes would suggest.
        XCTAssertLessThan(sink.chunks, 200)
        _ = p
    }

    func testTerminateKillsShellAndJobs() throws {
        let sink = Sink()
        // `set -m`: the background job gets its own process group, like a job in an
        // interactive shell, so killing only the shell's group would miss it.
        let p = try sh("set -m; sleep 100 & echo job:$!; trap '' HUP; while :; do sleep 0.1; done", sink: sink)
        XCTAssertTrue(sink.wait(for: "job:"), sink.text)
        let line = sink.text.components(separatedBy: .newlines).first { $0.contains("job:") } ?? ""
        let job = pid_t(line.replacingOccurrences(of: "job:", with: "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(job, 0)
        XCTAssertTrue(Self.alive(p.pid))
        XCTAssertTrue(Self.alive(job))
        XCTAssertTrue(PTYProcess.sessionMembers(of: p.pid).contains(job))

        PTYProcess.killGrace = 0.3
        defer { PTYProcess.killGrace = 1 }
        p.terminate()
        // The shell ignores SIGHUP here, so this also proves the SIGKILL follow-up.
        let end = Date().addingTimeInterval(5)
        while Date() < end, Self.alive(p.pid) || Self.alive(job) { usleep(20_000) }
        XCTAssertFalse(Self.alive(p.pid), "shell survived")
        XCTAssertFalse(Self.alive(job), "background job survived")
        // A hang-up is not reported as an exit.
        XCTAssertNil(sink.exitStatus)
    }

    func testLoginShellSetup() {
        XCTAssertEqual(TerminalHost.loginArgv0("/bin/zsh"), "-zsh")
        XCTAssertEqual(TerminalHost.usableShell("/no/such/shell"), "/bin/zsh")
        XCTAssertEqual(TerminalHost.usableShell("relative"), "/bin/zsh")
        XCTAssertEqual(TerminalHost.usableShell("/bin/sh"), "/bin/sh")
        let account = TerminalHost.Account(user: "u", home: "/Users/u", shell: "/bin/zsh")
        let env = TerminalHost.environment(term: "bad\nterm", account: account,
                                           inherited: ["TMPDIR": "/tmp/x", "FARHAND_DEBUG": "1", "DYLD_INSERT_LIBRARIES": "x"])
        XCTAssertTrue(env.contains("TERM=xterm-256color"))
        XCTAssertTrue(env.contains("COLORTERM=truecolor"))
        XCTAssertTrue(env.contains("HOME=/Users/u"))
        XCTAssertTrue(env.contains("TMPDIR=/tmp/x"))
        XCTAssertTrue(env.contains { $0.hasPrefix("LANG=") && $0.hasSuffix(".UTF-8") })
        XCTAssertFalse(env.contains { $0.hasPrefix("FARHAND_DEBUG") || $0.hasPrefix("DYLD_") })
        XCTAssertEqual(TerminalHost.environment(term: "xterm-kitty", account: account).first { $0.hasPrefix("TERM=") }, "TERM=xterm-kitty")
    }

    func testDisabledSettingBlocks() {
        var allowed = false
        let host = TerminalHost { allowed }
        XCTAssertEqual(host.terminalBlockedReason(), TerminalDefaults.disabledReason)
        allowed = true
        XCTAssertNil(host.terminalBlockedReason())
    }

    func testLoginShellStarts() throws {
        let sink = Sink()
        let t = try TerminalHost().openTerminal(cols: 80, rows: 24, term: "xterm-256color", events: sink.events)
        t.write(Data("echo farhand-$((6*7))\r".utf8))
        XCTAssertTrue(sink.wait(for: "farhand-42", timeout: 10), sink.text)
        t.write(Data("exit 5\r".utf8))
        wait(for: [sink.exited], timeout: 10)
        XCTAssertEqual(sink.exitStatus, 5)
    }
}
