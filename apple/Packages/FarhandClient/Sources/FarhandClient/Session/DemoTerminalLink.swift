import FarhandCore
import Foundation

/// A pretend shell on this device, for previews, screenshots and UI work without a
/// Mac: line editing with echo, a few commands (`ls`, `colors`, `clear`, `echo`,
/// `exit`), ANSI colors. It never touches the network.
@MainActor
public final class DemoTerminalLink: TerminalLink {
    public var onEvent: ((TerminalLinkEvent) -> Void)?
    /// Commands run, as if typed, right after the prompt first appears.
    public var script: [String]
    private var line = ""
    private var cols = 80
    private var live = false

    public init(script: [String] = []) {
        self.script = script
    }

    public func connect() {
        emit(.phase(.connecting("Finding your Mac…")))
        after(0.35) {
            self.live = true
            self.emit(.phase(.live))
            self.emit(.channelsOpen)
        }
    }

    public func send(_ message: FHChannelMessage) {
        guard live else { return }
        switch message.kind {
        case .terminalOpen(let o)?:
            cols = Int(o.cols)
            out("Last login: \(Self.loginDate) on ttys003\r\n")
            prompt()
            runScript()
        case .terminalResize(let r)?:
            cols = Int(r.cols)
        case .terminalInput(let i)?:
            type(i.data)
        default:
            break
        }
    }

    public func end() {
        live = false
        emit(.phase(.ended(.user)))
    }

    public func reconnect() {}

    // MARK: shell

    private static var loginDate: String {
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date().addingTimeInterval(-3600))
    }

    private func prompt() {
        out("\u{1b}[38;5;80mfarhand@mac\u{1b}[0m \u{1b}[1;34m~\u{1b}[0m \u{1b}[38;5;80m❯\u{1b}[0m ")
    }

    private func runScript() {
        var delay = 0.2
        for cmd in script {
            after(delay) { self.type(Data((cmd + "\r").utf8)) }
            delay += 0.15
        }
        script = []
    }

    private func type(_ data: Data) {
        for b in String(decoding: data, as: UTF8.self) {
            switch b {
            case "\r", "\n":
                out("\r\n")
                run(line.trimmingCharacters(in: .whitespaces))
                line = ""
            case "\u{7f}", "\u{8}":
                if !line.isEmpty { line.removeLast(); out("\u{8} \u{8}") }
            case "\u{3}":
                out("^C\r\n"); line = ""; prompt()
            case "\u{1b}":
                break
            default:
                if b.isASCII && (b.asciiValue ?? 0) < 0x20 { continue }
                line.append(b)
                out(String(b))
            }
        }
    }

    private func run(_ cmd: String) {
        let parts = cmd.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first ?? "" {
        case "":
            break
        case "ls":
            let entries: [(String, String)] = [
                ("Applications", "1;34"), ("Desktop", "1;34"), ("Documents", "1;34"), ("Downloads", "1;34"),
                ("Projects", "1;34"), ("build.sh", "1;32"), ("notes.md", "0"), ("photo.heic", "35"),
                ("archive.zip", "1;31"), ("Brewfile", "0"),
            ]
            let width = 14
            let perRow = max(1, cols / width)
            for (i, e) in entries.enumerated() {
                out("\u{1b}[\(e.1)m\(e.0)\u{1b}[0m" + String(repeating: " ", count: max(1, width - e.0.count)))
                if (i + 1) % perRow == 0 || i == entries.count - 1 { out("\r\n") }
            }
        case "colors":
            for base in [30, 90] {
                for c in 0..<8 { out("\u{1b}[\(base + c + 10)m   \u{1b}[0m") }
                out("\r\n")
            }
            out("\u{1b}[1mbold\u{1b}[0m \u{1b}[3mitalic\u{1b}[0m \u{1b}[4munderline\u{1b}[0m \u{1b}[32mgreen\u{1b}[0m \u{1b}[33myellow\u{1b}[0m \u{1b}[31mred\u{1b}[0m \u{1b}[36mcyan\u{1b}[0m\r\n")
        case "git":
            out("On branch \u{1b}[36mmain\u{1b}[0m\r\nChanges not staged for commit:\r\n")
            out("\t\u{1b}[31mmodified:   Sources/App.swift\u{1b}[0m\r\n\t\u{1b}[31mmodified:   README.md\u{1b}[0m\r\n")
            out("Untracked files:\r\n\t\u{1b}[31mnotes.md\u{1b}[0m\r\n")
        case "echo":
            out((parts.count > 1 ? parts[1] : "") + "\r\n")
        case "clear":
            out("\u{1b}[H\u{1b}[2J")
        case "exit":
            live = false
            emit(.message(Channel.terminalExit(status: 0)))
            return
        default:
            out("zsh: command not found: \(parts[0])\r\n")
        }
        prompt()
    }

    private func out(_ s: String) {
        emit(.message(Channel.terminalOutput(Data(s.utf8))))
    }

    private func emit(_ e: TerminalLinkEvent) { onEvent?(e) }

    private func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            body()
        }
    }
}
