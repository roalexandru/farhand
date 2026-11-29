@testable import FarhandCore
import E2EProtocol
import Foundation
import XCTest

/// Video over a lossy path, like an iPhone on the TURN relay away from home: the VM sends its
/// UDP through a slow, delayed, lossy pf dummynet pipe while the screen saver runs. The picture
/// must keep coming during the loss and after it. An iPhone showed 1–2 decoded frames for a
/// whole HEVC session over the relay while the Mac sent 15–50 fps (2026-11-29).
///
/// Run with `scripts/e2e-vm.sh run --suite loss`. Needs root SSH to the VM (its `keys/`).
final class FarhandVMLossTests: VMTestCase {
    override class var clientName: String { "E2E loss client" }

    func test01_pairing() throws {
        try pairThroughMacUI(wrongCodeFirst: false)
    }

    /// Like the relay seen from a phone away from home: 40 ms more delay, about 1.5 Mbit/s
    /// and 2% loss, with the screen saver moving the whole picture.
    func test02_videoKeepsComingOnASlowLossyPath() throws {
        try lossyRun(label: "loss", pipe: "bw 1500Kbit/s delay 40 plr 0.02")
    }

    private func lossyRun(label: String, pipe: String) throws {
        try vmRoot("dnctl -q flush; pfctl -a com.apple/farhand-e2e -F all 2>/dev/null; true")
        let (s, rec) = try connect()
        defer {
            s.end(); pump(2)
            _ = try? vmRoot("pfctl -a com.apple/farhand-e2e -F all 2>/dev/null; dnctl -q flush; true")
        }
        // No input: it would end the screen saver.
        func wiggle(_ seconds: TimeInterval) { pump(seconds) }
        _ = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "open -a ScreenSaverEngine"), as: ShellResult.self)
        defer { _ = try? agent.call(AgentAPI.Path.shell, ShellCommand(command: "killall ScreenSaverEngine"), as: ShellResult.self) }
        wiggle(5)
        let before = rec.counter.frames
        try vmRoot("dnctl pipe 1 config \(pipe) && echo 'dummynet out proto udp from any to any pipe 1' | pfctl -a com.apple/farhand-e2e -f - && pfctl -E 2>&1 | tail -1")
        wiggle(20)
        let during = rec.counter.frames - before
        try vmRoot("pfctl -a com.apple/farhand-e2e -F all 2>/dev/null; dnctl -q flush; true")
        wiggle(10)
        let after = rec.counter.frames - before - during
        let st = rec.stats
        print("METRIC e2e \(label) codec=\(st.codec) pipe=\"\(pipe)\" frames_before=\(before) frames_during_20s=\(during) frames_after_10s=\(after) decoded=\(st.framesDecoded) dropped=\(st.framesDropped)")
        XCTAssertGreaterThan(during, 60, "video stalled on the lossy path (\(st.codec))")
        XCTAssertGreaterThan(after, 30, "video didn't recover after the loss ended (\(st.codec))")
    }

    /// Runs a shell command as root in the VM over SSH.
    @discardableResult
    private func vmRoot(_ command: String) throws -> String {
        let dir = ProcessInfo.processInfo.environment["FARHAND_VM_DIR"] ?? "/Volumes/BotDisk/FarhandVM"
        let ip = ProcessInfo.processInfo.environment["FARHAND_VM_IP"] ?? "192.168.64.3"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-o", "BatchMode=yes", "-o", "UserKnownHostsFile=\(dir)/keys/known_hosts", "-i", "\(dir)/keys/id_ed25519",
                       "root@\(ip)", command]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard p.terminationStatus == 0 else { throw NSError(domain: "vmRoot", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "\(command): \(text)"]) }
        return text
    }
}
