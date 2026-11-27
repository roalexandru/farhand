import Darwin
import FarhandCore
import Foundation
import os

public enum PTYError: LocalizedError {
    case spawnFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .spawnFailed(let e): "forkpty failed: \(String(cString: strerror(e)))"
        }
    }
}

/// A child process on a pseudo-terminal (forkpty). Output is read on a background
/// queue and delivered in chunks of at most `chunkSize` bytes, coalesced over about
/// `coalesceInterval`, so a chatty program doesn't produce one message per byte.
///
/// `exit` fires once, after the last `output`, with the shell-style status (exit
/// code, or 128 + signal). `terminate()` hangs up instead: SIGHUP to every process
/// in the child's session, SIGKILL to whatever is left after `killGrace`, and no
/// `exit` event. Thread-safe.
public final class PTYProcess: HostTerminal, @unchecked Sendable {
    public let pid: pid_t
    public static var chunkSize = ChannelLimits.terminalChunkBytes
    public static var coalesceInterval: DispatchTimeInterval = .milliseconds(8)
    public static var killGrace: TimeInterval = 1
    /// Typed input waiting for the PTY is capped; beyond this it is dropped.
    public static let maxPendingInput = 1 << 20

    private let master: Int32
    private let events: HostTerminalEvents
    private let queue = DispatchQueue(label: "farhand.pty", qos: .userInitiated)
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "terminal")
    private let state = OSAllocatedUnfairLock(initialState: false) // terminated
    // queue-confined
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var processSource: DispatchSourceProcess?
    private var pendingOutput = Data()
    private var flushScheduled = false
    private var pendingInput = Data()
    private var readingPaused = false
    private var readEOF = false
    private var exited = false
    private var masterClosed = false

    /// Starts `executable` with `arguments` (argv, including argv[0]) and exactly
    /// `environment` ("KEY=value"), in `directory`, on a `cols` x `rows` PTY.
    public init(executable: String, arguments: [String], environment: [String], directory: String?,
                cols: Int, rows: Int, events: HostTerminalEvents) throws {
        self.events = events
        // Everything the child touches is allocated before fork: between fork and exec
        // only async-signal-safe C calls run.
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        let path = strdup(executable)
        let dir = directory.map { strdup($0) } ?? nil
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
            free(path)
            free(dir)
        }
        var size = Self.winsize(cols: cols, rows: rows)
        let maxFD = min(Int32(getdtablesize()), 65_536)
        var fd: Int32 = -1
        let child = argv.withUnsafeBufferPointer { argvBuf in
            envp.withUnsafeBufferPointer { envpBuf in
                Self.forkExec(master: &fd, size: &size, path: path, argv: argvBuf.baseAddress!,
                              envp: envpBuf.baseAddress!, dir: dir, maxFD: maxFD)
            }
        }
        guard child > 0 else { throw PTYError.spawnFailed(errno) }
        pid = child
        master = fd
        // UTF-8 line editing (backspace over multi-byte characters) and non-blocking reads.
        var t = termios()
        if tcgetattr(fd, &t) == 0 {
            t.c_iflag |= tcflag_t(IUTF8)
            tcsetattr(fd, TCSANOW, &t)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        queue.async { self.startSources() }
    }

    deinit {
        if !masterClosed { close(master) }
    }

    /// forkpty + exec. The child resets signal state inherited from the app (an ignored
    /// SIGPIPE would otherwise survive exec and break `yes | head`), closes every
    /// inherited descriptor above stderr, and execs.
    private static func forkExec(master: inout Int32, size: inout winsize, path: UnsafeMutablePointer<CChar>?,
                                 argv: UnsafePointer<UnsafeMutablePointer<CChar>?>,
                                 envp: UnsafePointer<UnsafeMutablePointer<CChar>?>,
                                 dir: UnsafeMutablePointer<CChar>?, maxFD: Int32) -> pid_t {
        let pid = forkpty(&master, nil, nil, &size)
        if pid != 0 { return pid }
        // Child.
        var empty = sigset_t()
        sigemptyset(&empty)
        sigprocmask(SIG_SETMASK, &empty, nil)
        for sig in 1..<NSIG { signal(sig, SIG_DFL) }
        var fd: Int32 = 3
        while fd < maxFD { close(fd); fd += 1 }
        if let dir { chdir(dir) }
        execve(path, argv, envp)
        _exit(127)
    }

    static func winsize(cols: Int, rows: Int) -> winsize {
        Darwin.winsize(ws_row: UInt16(clamping: max(1, rows)), ws_col: UInt16(clamping: max(1, cols)), ws_xpixel: 0, ws_ypixel: 0)
    }

    private var isTerminated: Bool { state.withLock { $0 } }

    // MARK: HostTerminal

    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        queue.async {
            guard !self.masterClosed else { return }
            let room = Self.maxPendingInput - self.pendingInput.count
            guard room > 0 else { return }
            self.pendingInput.append(data.prefix(room))
            self.drainInput()
        }
    }

    public func resize(cols: Int, rows: Int) {
        queue.async {
            guard !self.masterClosed else { return }
            var size = Self.winsize(cols: cols, rows: rows)
            _ = ioctl(self.master, TIOCSWINSZ, &size)
        }
    }

    public func setReadingPaused(_ paused: Bool) {
        queue.async {
            guard paused != self.readingPaused, let src = self.readSource, !self.readEOF else { return }
            self.readingPaused = paused
            if paused { src.suspend() } else { src.resume() }
        }
    }

    public func terminate() {
        let first = state.withLock { done -> Bool in
            defer { done = true }
            return !done
        }
        guard first else { return }
        // Signal right away (the emergency hotkey returns only once this is done);
        // the descriptor and sources are cleaned up on the queue.
        Self.signalSession(of: pid, SIGHUP)
        let pid = self.pid
        queue.async {
            self.closeMaster()
            self.queue.asyncAfter(deadline: .now() + Self.killGrace) {
                Self.signalSession(of: pid, SIGKILL)
            }
        }
    }

    /// Sends `sig` to every process in `leader`'s session (the shell and its jobs, which
    /// a job-control shell puts in their own process groups). Stopped jobs get SIGCONT
    /// so they see a SIGHUP. Processes that left the session (daemons) are untouched,
    /// as when a Terminal window closes.
    static func signalSession(of leader: pid_t, _ sig: Int32) {
        var pids = sessionMembers(of: leader)
        if !pids.contains(leader) { pids.append(leader) }
        for p in pids {
            kill(p, sig)
            if sig == SIGHUP { kill(p, SIGCONT) }
        }
    }

    static func sessionMembers(of leader: pid_t) -> [pid_t] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var buf = [pid_t](repeating: 0, count: Int(n) + 64)
        let count = buf.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        return buf.prefix(Int(count)).filter { $0 > 0 && getsid($0) == leader }
    }

    // MARK: queue

    private func startSources() {
        let r = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        r.setEventHandler { [weak self] in self?.readAvailable() }
        readSource = r
        r.resume()
        let p = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        // Holds self until the child is reaped, so no zombie is left behind.
        p.setEventHandler { self.reap() }
        processSource = p
        p.resume()
        // The child may have exited before the source was armed.
        reap()
    }

    private func readAvailable() {
        guard !masterClosed else { return }
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        var total = 0
        // Bounded per event so one busy terminal can't starve the queue.
        while total < 64 * 1024 {
            let n = buf.withUnsafeMutableBytes { Darwin.read(master, $0.baseAddress, $0.count) }
            if n > 0 {
                pendingOutput.append(contentsOf: buf[0..<n])
                total += n
                continue
            }
            if n < 0, errno == EAGAIN || errno == EINTR { break }
            // 0 or EIO: every process closed the slave side.
            readEOF = true
            readSource?.cancel()
            readSource = nil
            break
        }
        if pendingOutput.count >= Self.chunkSize || readEOF {
            flushOutput()
        } else if !pendingOutput.isEmpty, !flushScheduled {
            flushScheduled = true
            queue.asyncAfter(deadline: .now() + Self.coalesceInterval) { [weak self] in
                self?.flushScheduled = false
                self?.flushOutput()
            }
        }
    }

    private func flushOutput() {
        guard !pendingOutput.isEmpty else { return }
        let data = pendingOutput
        pendingOutput.removeAll(keepingCapacity: true)
        guard !isTerminated else { return }
        for chunk in Channel.chunks(data, size: Self.chunkSize) { events.output(chunk) }
    }

    private func drainInput() {
        while !pendingInput.isEmpty {
            let n = pendingInput.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
            if n > 0 { pendingInput.removeFirst(n); continue }
            if n < 0, errno == EINTR { continue }
            if n < 0, errno == EAGAIN {
                // The shell isn't reading; continue when the PTY has room.
                guard writeSource == nil else { return }
                let w = DispatchSource.makeWriteSource(fileDescriptor: master, queue: queue)
                w.setEventHandler { [weak self] in
                    guard let self else { return }
                    self.writeSource?.cancel()
                    self.writeSource = nil
                    self.drainInput()
                }
                writeSource = w
                w.resume()
                return
            }
            pendingInput.removeAll()
            return
        }
    }

    private func reap() {
        guard !exited else { return }
        var status: Int32 = 0
        let r = waitpid(pid, &status, WNOHANG)
        guard r == pid || (r < 0 && errno == ECHILD) else { return }
        exited = true
        processSource?.cancel()
        processSource = nil
        // Whatever the shell wrote last is still in the PTY buffer.
        if !readEOF { readAvailable() }
        flushOutput()
        let code = r == pid ? Self.shellStatus(status) : -1
        if !isTerminated { events.exit(code, "") }
        log.info("terminal process exited (\(code, privacy: .public))")
        // Hang up anything the shell left behind on this terminal.
        closeMaster()
    }

    /// wait(2) status as a shell reports it: the exit code, or 128 + signal number.
    static func shellStatus(_ status: Int32) -> Int32 {
        let sig = status & 0x7F
        return sig == 0 ? (status >> 8) & 0xFF : 128 + sig
    }

    private func closeMaster() {
        guard !masterClosed else { return }
        masterClosed = true
        pendingInput.removeAll()
        // Close only once dispatch has let go of the descriptor.
        let group = DispatchGroup()
        for src in [readSource as DispatchSourceProtocol?, writeSource].compactMap({ $0 }) {
            group.enter()
            src.setCancelHandler { group.leave() }
            src.cancel()
        }
        if readingPaused { readSource?.resume() }
        readSource = nil
        writeSource = nil
        let fd = master
        group.notify(queue: queue) { close(fd) }
    }
}
