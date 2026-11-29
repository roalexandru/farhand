import AppKit
import CryptoKit
import E2EProtocol
import Foundation

// FarhandE2EAgent: runs in the test VM's GUI session (LaunchAgent, see scripts/e2e-vm.sh)
// and answers the end-to-end tests over HTTP on 127.0.0.1 only. It observes what the
// Farhand host did (clicks, typing, clipboard, received files) and drives the Mac side
// of pairing and revoking. Test VM only: it has Accessibility, Post Event and Full Disk
// Access there, and /shell runs commands as the test user.

let app = NSApplication.shared
app.setActivationPolicy(.regular)
var target: TargetWindow?

let filesDir = URL(fileURLWithPath: "/Users/Shared/farhand-e2e/files")
let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
let encoder = JSONEncoder()
let decoder = JSONDecoder()

func reply<T: Encodable>(_ v: T) -> (Int, Data) { (200, try! encoder.encode(v)) }
func fail(_ msg: String) -> (Int, Data) { (500, try! encoder.encode(AgentError(msg))) }
func body<T: Decodable>(_ t: T.Type, _ d: Data) throws -> T { try decoder.decode(t, from: d) }

func sha256(_ url: URL) -> String? {
    guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? h.close() }
    var hasher = SHA256()
    while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func quarantine(_ url: URL) -> String? {
    let name = "com.apple.quarantine"
    let n = getxattr(url.path, name, nil, 0, 0, 0)
    guard n > 0 else { return nil }
    var buf = [UInt8](repeating: 0, count: n)
    getxattr(url.path, name, &buf, n, 0, 0)
    return String(decoding: buf, as: UTF8.self)
}

func info(_ url: URL) -> FileInfo? {
    guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, let sum = sha256(url) else { return nil }
    return FileInfo(path: url.path, size: size, sha256: sum, quarantine: quarantine(url))
}

func showTarget() -> TargetState {
    FarhandUI.hideOtherApps()
    let w = target ?? TargetWindow()
    target = w
    w.reset()
    w.setFrame(NSScreen.main!.visibleFrame, display: true)
    w.makeKeyAndOrderFront(nil)
    w.orderFrontRegardless()
    NSRunningApplication.current.activate()
    app.activate()
    w.makeFirstResponder(w.textView)
    return w.state
}

func run(_ command: String) -> ShellResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-c", command]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return ShellResult(status: -1, output: "\(error)") }
    let deadline = Date().addingTimeInterval(30)
    while p.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    if p.isRunning { p.terminate() }
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return ShellResult(status: p.terminationStatus, output: out)
}

func handle(_ method: String, _ path: String, _ data: Data) -> (Int, Data) {
    do {
        switch path {
        case AgentAPI.Path.health:
            // CoreGraphics, not NSScreen: it reflects a resolution change at once.
            let s = CGDisplayBounds(CGMainDisplayID())
            return reply(Health(ok: true, axTrusted: AXIsProcessTrusted(), postEventAllowed: CGPreflightPostEventAccess(),
                                screen: Rect(x: 0, y: 0, w: Double(s.width), h: Double(s.height)), user: NSUserName()))
        case AgentAPI.Path.prompts:
            return reply(Names(names: Prompts.allow()))
        case AgentAPI.Path.targetShow:
            return reply(showTarget())
        case AgentAPI.Path.targetState:
            guard let t = target else { return fail("target not shown") }
            return reply(t.state)
        case AgentAPI.Path.pasteboard:
            let pb = NSPasteboard.general
            let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.map(\.path) ?? []
            let image = NSImage(pasteboard: pb).map { [Double($0.size.width), Double($0.size.height)] }
            let text = files.isEmpty ? pb.string(forType: .string) : nil
            return reply(PasteboardState(text: text, files: files, imageSize: image, types: pb.types?.map(\.rawValue) ?? []))
        case AgentAPI.Path.pasteboardSet:
            let s = try body(PasteboardSet.self, data)
            let pb = NSPasteboard.general
            pb.clearContents()
            if let t = s.text { pb.setString(t, forType: .string) }
            if let f = s.file { pb.writeObjects([URL(fileURLWithPath: f) as NSURL]) }
            return reply(Empty())
        case AgentAPI.Path.filesMake:
            let m = try body(MakeFile.self, data)
            try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
            let url = filesDir.appendingPathComponent((m.name as NSString).lastPathComponent)
            var bytes = [UInt8](repeating: 0, count: m.size)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            try Data(bytes).write(to: url)
            return reply(info(url)!)
        case AgentAPI.Path.downloads:
            let p = try body(Prefix.self, data)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: downloads.path)) ?? []
            return reply(names.filter { $0.hasPrefix(p.prefix) && !$0.hasSuffix(".part") }.sorted()
                .compactMap { info(downloads.appendingPathComponent($0)) })
        case AgentAPI.Path.downloadsClear:
            let p = try body(Prefix.self, data)
            guard p.prefix.hasPrefix("e2e-") else { return fail("only e2e- files can be cleared") }
            for n in (try? FileManager.default.contentsOfDirectory(atPath: downloads.path)) ?? [] where n.hasPrefix(p.prefix) {
                try? FileManager.default.removeItem(at: downloads.appendingPathComponent(n))
            }
            return reply(Empty())
        case AgentAPI.Path.forceQuit:
            return reply(Flag(ForceQuit.window() != nil))
        case AgentAPI.Path.forceQuitClose:
            ForceQuit.close()
            return reply(Flag(AX.wait(3) { ForceQuit.window() == nil ? true : nil } ?? false))
        case AgentAPI.Path.farhand:
            return reply(FarhandUI.state())
        case AgentAPI.Path.pairLink:
            return reply(Invite(url: try FarhandUI.pairingLink()))
        case AgentAPI.Path.pairState:
            return reply(Texts(texts: FarhandUI.pairTexts()))
        case AgentAPI.Path.pairApprove:
            try FarhandUI.approve(try body(Code.self, data).code)
            return reply(Empty())
        case AgentAPI.Path.pairClose:
            FarhandUI.closePair()
            return reply(Empty())
        case AgentAPI.Path.revoke:
            return reply(Names(names: try FarhandUI.revoke(try body(Names.self, data).names)))
        case AgentAPI.Path.menu:
            return reply(Texts(texts: try FarhandUI.menuTexts()))
        case AgentAPI.Path.menuOpen:
            return reply(Texts(texts: FarhandUI.menuTitles(try FarhandUI.openMenu())))
        case AgentAPI.Path.unpause:
            return reply(Texts(texts: try FarhandUI.unpause()))
        case AgentAPI.Path.pause:
            return reply(Texts(texts: try FarhandUI.setPaused(try body(Flag.self, data).value)))
        case AgentAPI.Path.defaults:
            FarhandUI.setDefault(try body(DefaultValue.self, data))
            return reply(Empty())
        case AgentAPI.Path.lockScreen:
            Keyboard.lockScreen()
            return reply(Empty())
        case AgentAPI.Path.option:
            Keyboard.option(try body(Flag.self, data).value)
            return reply(Empty())
        case AgentAPI.Path.hotkeyEnd:
            Keyboard.endSessionHotkey()
            return reply(Empty())
        case AgentAPI.Path.axDump:
            let b = try body(Prefix.self, data).prefix
            guard let a = NSRunningApplication.runningApplications(withBundleIdentifier: b).first else { return fail("\(b) isn't running") }
            let ax = AX.app(a.processIdentifier)
            var text = AX.dump(ax)
            if let bar = AX.element(ax, "AXExtrasMenuBar") { text += "-- AXExtrasMenuBar\n" + AX.dump(bar) }
            return reply(ShellResult(status: 0, output: text))
        case AgentAPI.Path.shell:
            return reply(run(try body(ShellCommand.self, data).command))
        default:
            return (404, try! encoder.encode(AgentError("no route \(method) \(path)")))
        }
    } catch let e as AgentError {
        return fail(e.error)
    } catch {
        return fail("\(error)")
    }
}

FarhandUI.hideTarget = { target?.orderOut(nil) }

let port = UInt16(ProcessInfo.processInfo.environment["FARHAND_E2E_AGENT_PORT"] ?? "") ?? AgentAPI.defaultPort
let server = try HTTPServer(port: port, handler: handle)
server.start()
print("FarhandE2EAgent on 127.0.0.1:\(port), AX trusted: \(AXIsProcessTrusted())")
app.run()
