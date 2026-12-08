import E2EProtocol
@testable import FarhandCore
import Foundation
import XCTest

/// End-to-end against the real Farhand Mac app running in the test VM: this process is
/// the client (FarhandCore, as the apps use it), FarhandE2EAgent in the VM observes the
/// Mac and plays the person at it. Tests run in name order and share one pairing.
///
/// Run with scripts/e2e-vm.sh (it starts the VM, wrangler dev and the tunnels). Skipped
/// unless FARHAND_E2E_AGENT (e.g. http://127.0.0.1:8790) and FARHAND_WORKER_URL are set.
final class FarhandVMTests: VMTestCase {
    // MARK: Tests

    /// QR pairing through the real Pair a Device window: a wrong code is refused, the
    /// right one pairs.
    func test01_pairing() throws {
        try pairThroughMacUI(wrongCodeFirst: true)
    }

    /// Video arrives, the banner shows while controlled, displays are listed, and the path
    /// is direct.
    func test02_videoAndDisplays() throws {
        let t0 = Date()
        let (s, rec) = try sharedSession()
        print("METRIC e2e first_frame_ms=\(Int(s.timings.firstFrameMs ?? Date().timeIntervalSince(t0) * 1000))")
        let list = try XCTUnwrap(rec.displayList)
        XCTAssertGreaterThanOrEqual(list.displays.count, 1)
        XCTAssertTrue(list.displays.contains { $0.displayID == list.currentDisplayID })
        let f = try XCTUnwrap(rec.features)
        XCTAssertTrue(f.files)
        XCTAssertTrue(f.displaySelect)
        try waitFor(5, "amber banner on the Mac") { (try agent.call(AgentAPI.Path.farhand) as FarhandState).bannerVisible }
        try waitFor(10, "route in stats") { rec.stats.route != .unknown }
        print("METRIC e2e route=\(rec.stats.route.rawValue) path=\(rec.stats.path.rawValue)")
        XCTAssertNotEqual(rec.stats.route, .relay, "VM and host share a network: the path should be direct")
        let frames = rec.counter.frames
        _ = try agent.call(AgentAPI.Path.targetShow, as: TargetState.self) // changes the screen
        try waitFor(5, "more frames after the screen changed") { rec.counter.frames > frames }
    }

    /// Left, double and right clicks land where they were aimed; scrolling scrolls.
    func test03_pointer() throws {
        let (s, rec) = try sharedSession()
        let target: TargetState = try agent.call(AgentAPI.Path.targetShow)
        let (x, y) = (target.pad.midX, target.pad.midY)

        try click(s, rec, at: x, y)
        let first = try wait(5, "click at the Mac") { () -> Click? in
            (try agent.call(AgentAPI.Path.targetState) as TargetState).clicks.first
        }
        XCTAssertEqual(first.button, 0)
        XCTAssertEqual(first.x, x, accuracy: 3, "click x")
        XCTAssertEqual(first.y, y, accuracy: 3, "click y")

        try click(s, rec, at: x + 100, y, count: 2)
        try waitFor(5, "double click") {
            (try agent.call(AgentAPI.Path.targetState) as TargetState).clicks.contains { $0.count == 2 && $0.button == 0 }
        }
        try click(s, rec, at: x - 100, y, button: .right)
        let right = try wait(5, "right click") { () -> Click? in
            (try agent.call(AgentAPI.Path.targetState) as TargetState).clicks.first { $0.button == 1 }
        }
        XCTAssertEqual(right.x, x - 100, accuracy: 3)

        s.send(Channel.scroll(dx: 0, dy: 0, phase: .began))
        for _ in 0..<6 { s.send(Channel.scroll(dx: 0, dy: -40, phase: .changed)); pump(0.02) }
        s.send(Channel.scroll(dx: 0, dy: 0, phase: .ended))
        try waitFor(5, "scroll at the Mac") { (try agent.call(AgentAPI.Path.targetState) as TargetState).scrollY != 0 }
    }

    /// HID keys (with Shift and Return) and Unicode text input reach the focused text view.
    func test04_keyboard() throws {
        let (s, rec) = try sharedSession()
        let target: TargetState = try agent.call(AgentAPI.Path.targetShow)
        try click(s, rec, at: target.pad.midX, target.pad.midY) // the agent's window is key
        pump(0.3)
        key(s, 0x0B) // h
        key(s, 0x0C) // i
        s.send(Channel.key(usage: 0xE1, down: true, modifiers: 0x02)) // LShift
        key(s, 0x1E, modifiers: 0x02) // 1 → !
        s.send(Channel.key(usage: 0xE1, down: false, modifiers: 0))
        key(s, 0x28) // Return
        s.send(Channel.text("Grüße ✓ 日本"))
        let expected = "hi!\nGrüße ✓ 日本"
        try waitFor(5, "typed text at the Mac") { (try agent.call(AgentAPI.Path.targetState) as TargetState).text == expected }
    }

    /// ⌘⌥Esc opens Force Quit Applications on the Mac (synthesized ⌘⌥Esc is ignored by
    /// macOS; InputInjector opens it another way).
    func test05_forceQuit() throws {
        let (s, _) = try sharedSession()
        s.send(Channel.key(usage: 0xE3, down: true, modifiers: 0x08))  // LGUI
        s.send(Channel.key(usage: 0xE2, down: true, modifiers: 0x0C))  // LAlt
        key(s, 0x29, modifiers: 0x0C)                                   // Esc
        s.send(Channel.key(usage: 0xE2, down: false, modifiers: 0x08))
        s.send(Channel.key(usage: 0xE3, down: false, modifiers: 0))
        try waitFor(8, "Force Quit window") { (try agent.call(AgentAPI.Path.forceQuit) as Flag).value }
        XCTAssertTrue((try agent.call(AgentAPI.Path.forceQuitClose) as Flag).value, "Force Quit closes")
    }

    /// Text clipboard both ways.
    func test06_clipboard() throws {
        let (s, rec) = try sharedSession()
        let toMac = "e2e to Mac \(UUID().uuidString.prefix(8)) — ✓"
        s.send(Channel.clipboard(toMac))
        try waitFor(5, "clipboard at the Mac") { (try agent.call(AgentAPI.Path.pasteboard) as PasteboardState).text == toMac }

        let fromMac = "e2e from Mac \(UUID().uuidString.prefix(8))"
        try agent.post(AgentAPI.Path.pasteboardSet, PasteboardSet(text: fromMac))
        s.requestHostClipboard()
        try waitFor(5, "clipboard from the Mac") { rec.clipboardTexts.contains(fromMac) }
    }

    /// Shared clipboard: text copied on the Mac reaches the client by itself; the client's
    /// own text isn't echoed back, and a password manager's concealed item is never sent.
    func test06c_sharedClipboard() throws {
        let (s, rec) = try sharedSession()
        XCTAssertEqual(rec.features?.clipboardSync, true, "the Mac shares its clipboard")
        let token = UUID().uuidString.prefix(8)
        let copied = "copied on the Mac \(token) ✓"
        try agent.post(AgentAPI.Path.pasteboardSet, PasteboardSet(text: copied))
        try waitFor(3, "the copy reached the client by itself") { rec.clipboardTexts.contains(copied) }

        let toMac = "from the client \(token)"
        s.send(Channel.clipboard(toMac))
        try waitFor(5, "clipboard at the Mac") { (try agent.call(AgentAPI.Path.pasteboard) as PasteboardState).text == toMac }

        let secret = "concealed \(token)"
        // JavaScript for Automation in single quotes, so zsh leaves its $(...) alone.
        let jxa = #"ObjC.import("AppKit"); var pb = $.NSPasteboard.generalPasteboard; pb.clearContents; "#
            + #"pb.declareTypesOwner($(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]), null); "#
            + #"pb.setStringForType($("\#(secret)"), $("public.utf8-plain-text"))"#
        let r: ShellResult = try agent.call(AgentAPI.Path.shell, ShellCommand(command: "osascript -l JavaScript -e '\(jxa)'"), as: ShellResult.self)
        XCTAssertEqual(r.status, 0, r.output)
        try waitFor(3, "concealed item on the Mac") { (try agent.call(AgentAPI.Path.pasteboard) as PasteboardState).text == secret }
        pump(2) // four checks of the Mac's pasteboard
        XCTAssertFalse(rec.clipboardTexts.contains(toMac), "the client's own text came back")
        XCTAssertFalse(rec.clipboardTexts.contains(secret), "a concealed item was sent")
    }

    /// The iPhone's Paste key: copied lines typed into Terminal on the Mac, Return between,
    /// run by its shell (Terminal takes the synthetic Unicode text as typing).
    func test06b_pasteIntoTerminal() throws {
        let (s, _) = try sharedSession()
        let token = UUID().uuidString.prefix(8)
        let file = "/tmp/farhand-e2e-paste-\(token)"
        func shell(_ c: String) throws -> ShellResult { try agent.call(AgentAPI.Path.shell, ShellCommand(command: c), as: ShellResult.self) }
        _ = try shell("open -a Terminal && sleep 2 && osascript -e 'tell application \"Terminal\" to activate'")
        defer { _ = try? shell("killall Terminal; rm -f \(file)") }
        pump(2)
        let pasted = "echo 'one \(token) Grüße ✓' > \(file)\r\necho two \(token) >> \(file)\n"
        for m in try XCTUnwrap(Channel.paste(pasted)) { s.send(m) }
        let expected = "one \(token) Grüße ✓\ntwo \(token)\n"
        try waitFor(8, "pasted commands ran in Terminal") { (try? shell("cat \(file) 2>/dev/null"))?.output == expected }
    }

    /// Files both ways (checked by SHA-256, quarantined on the Mac) and a clipboard image.
    func test07_files() throws {
        try agent.post(AgentAPI.Path.downloadsClear, Prefix(prefix: "e2e-"))
        let (s, rec) = try sharedSession()

        // Client → Mac: lands in ~/Downloads, intact and quarantined.
        let id = UUID().uuidString.prefix(8)
        let name = "e2e-up-\(id).bin"
        var bytes = [UInt8](repeating: 0, count: 700_000)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = Data(bytes)
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: local)
        let t0 = Date()
        s.sendFiles([local])
        let got = try wait(30, "upload in the Mac's Downloads") { () -> FileInfo? in
            (try agent.call(AgentAPI.Path.downloads, Prefix(prefix: "e2e-up-\(id)")) as [FileInfo]).first
        }
        print("METRIC e2e upload_700k_ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        XCTAssertEqual(got.size, data.count)
        XCTAssertEqual(got.sha256, sha256Hex(data))
        XCTAssertNotNil(got.quarantine, "received files are quarantined")
        try waitFor(5, "sent event") { rec.files.contains { if case .sent(name, _, _) = $0 { true } else { false } } }

        // Mac → client: a copied file, fetched with FileRequest.
        let made: FileInfo = try agent.call(AgentAPI.Path.filesMake, MakeFile(name: "e2e-down-\(id).bin", size: 300_000))
        try agent.post(AgentAPI.Path.pasteboardSet, PasteboardSet(file: made.path))
        s.requestHostClipboard()
        let url = try wait(30, "file from the Mac") { () -> URL? in
            for e in rec.files { if case .receivedFile(let u, "e2e-down-\(id).bin", _, _) = e { return u } }
            return nil
        }
        XCTAssertEqual(sha256Hex(try Data(contentsOf: url)), made.sha256)

        // A clipboard image goes on the Mac's pasteboard, not into Downloads.
        s.sendClipboard(makePNG(width: 64, height: 48), name: "e2e.png", mimeType: "image/png")
        try waitFor(10, "image on the Mac's pasteboard") {
            (try agent.call(AgentAPI.Path.pasteboard) as PasteboardState).imageSize == [64, 48]
        }
        try agent.post(AgentAPI.Path.downloadsClear, Prefix(prefix: "e2e-"))
    }

    /// With "Allow file transfer" off, the Mac refuses an offer and nothing is written.
    func test08_fileTransferOff() throws {
        endShared()
        try agent.post(AgentAPI.Path.defaults, DefaultValue(key: "host.allowFileTransfer", bool: false))
        defer { try? agent.post(AgentAPI.Path.defaults, DefaultValue(key: "host.allowFileTransfer", bool: true)) }
        pump(1)
        let (s, rec) = try connect()
        XCTAssertEqual(rec.features?.files, false, "a new session is told files are off")
        let name = "e2e-refused-\(UUID().uuidString.prefix(8)).bin"
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try Data(repeating: 7, count: 10_000).write(to: local)
        s.sendFiles([local])
        try waitFor(10, "offer refused") {
            rec.files.contains { if case .failed(name, _, _, true) = $0 { true } else { false } }
        }
        pump(1)
        XCTAssertTrue((try agent.call(AgentAPI.Path.downloads, Prefix(prefix: name)) as [FileInfo]).isEmpty)
    }

    /// A terminal-only session runs a shell command; files are not offered.
    func test09_terminal() throws {
        let (s, rec) = try connect(terminalOnly: true)
        XCTAssertEqual(rec.features?.files, false)
        s.send(Channel.terminalOpen(cols: 100, rows: 30))
        pump(0.5)
        for m in Channel.terminalInputs(Data("echo e2e-$((6*7))\n".utf8)) { s.send(m) }
        try waitFor(10, "command output") { rec.terminalOutput.contains("e2e-42") }
        for m in Channel.terminalInputs(Data("exit\n".utf8)) { s.send(m) }
        try waitFor(5, "terminal exit") { rec.messages.contains { if case .terminalExit? = $0.kind { true } else { false } } }
    }

    /// A client can run the Mac's display at another resolution: capture, video and input
    /// follow it, and the Mac's own resolution comes back when the session ends.
    func test10_resolution() throws {
        let own = try agent.call(AgentAPI.Path.health, as: Health.self).screen
        let (s, rec) = try connect()
        XCTAssertEqual(rec.features?.resolution, true)
        let list = try XCTUnwrap(rec.displayList)
        print("E2E display \(Int(own.w))x\(Int(own.h)) pt; modes: \(list.modes.map { "\($0.widthPt)x\($0.heightPt)\($0.hidpi ? "@2x" : "")" })")
        XCTAssertFalse(list.resolutionChanged)
        guard let target = list.modes.first(where: { Double($0.widthPt) != own.w || Double($0.heightPt) != own.h }) else {
            throw XCTSkip("the VM's display offers only its current resolution")
        }
        let t0 = Date()
        s.setResolution(target)
        try waitFor(10, "the Mac runs at \(target.widthPt)x\(target.heightPt)") {
            let now = try agent.call(AgentAPI.Path.health, as: Health.self).screen
            return now.w == Double(target.widthPt) && now.h == Double(target.heightPt)
        }
        try waitFor(10, "the client is told the new size") {
            guard let l = rec.displayList, l.resolutionChanged, let size = try? displaySize(rec) else { return false }
            return size.w == Double(target.widthPt) && size.h == Double(target.heightPt)
        }
        print("METRIC e2e resolution_switch_ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        // Capture restarts at the new size and says so with DisplayInfo.
        try waitFor(10, "capture at the new size") {
            rec.messages.contains { if case .display(let d)? = $0.kind { d.widthPt == target.widthPt && d.heightPt == target.heightPt } else { false } }
        }
        print("METRIC e2e resolution_capture_ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        XCTAssertEqual(rec.phase, .live, "the session carries on at the new resolution")

        // Video keeps coming, and a click lands where it was aimed on the resized screen.
        let frames = rec.counter.frames
        let target2: TargetState = try agent.call(AgentAPI.Path.targetShow)
        try waitFor(5, "frames at the new size") { rec.counter.frames > frames }
        try click(s, rec, at: target2.pad.midX, target2.pad.midY)
        let c = try wait(5, "click at the new resolution") { () -> Click? in
            (try agent.call(AgentAPI.Path.targetState) as TargetState).clicks.first
        }
        XCTAssertEqual(c.x, target2.pad.midX, accuracy: 3)
        XCTAssertEqual(c.y, target2.pad.midY, accuracy: 3)

        // A mode the display doesn't offer is ignored.
        var bogus = FHDisplayMode(); bogus.widthPt = 1234; bogus.heightPt = 567
        s.setResolution(bogus)
        pump(1.5)
        XCTAssertEqual(try agent.call(AgentAPI.Path.health, as: Health.self).screen.w, Double(target.widthPt))

        s.end()
        try waitFor(10, "the Mac's own resolution is back after End") {
            let now = try agent.call(AgentAPI.Path.health, as: Health.self).screen
            return now.w == own.w && now.h == own.h
        }
    }

    /// Zoom detail on the real Mac: an area's frames show exactly that part of the screen
    /// (checked against the target window's dark/white edge, in pixels), every frame of an
    /// area carries its marker, a pan switches without a stray frame, and the whole display
    /// comes back.
    func test10c_zoomDetail() throws {
        let (s, rec) = try connect()
        XCTAssertEqual(rec.features?.viewport, true)
        let target: TargetState = try agent.call(AgentAPI.Path.targetShow)
        let size = try displaySize(rec)
        pump(1.5)
        let edge = (target.pad.y + target.pad.h) / size.h                 // normalized
        print("E2E zoom: display \(size.w)x\(size.h) pt, pad/text edge at \(String(format: "%.4f", edge))")
        func applied() -> [FHViewportApplied] { rec.messages.compactMap { if case .viewportApplied(let a)? = $0.kind { a } else { nil } } }

        // Low quality streams 1280 px wide, so an area can bring real detail on the VM's
        // 1920-px display (at full quality the stream already has every pixel).
        s.setQuality(.low)
        try waitFor(5, "whole frames at Low") { rec.counter.frame(marker: nil).map { $0.width == 1280 } ?? false }
        pump(0.5)
        // Reference: the edge in a whole frame, where the method itself must agree.
        let whole = try wait(5, "a whole frame") { rec.counter.frame(marker: nil) }
        let wholeH = Int(whole.height)
        let wholeRow = try XCTUnwrap(FrameCounter.firstBrightRow(whole, x: 0.5, from: Int(Double(wholeH) * (edge - 0.1))))
        print("E2E zoom: whole \(whole.width)x\(whole.height), edge row \(wholeRow), expected \(String(format: "%.1f", edge * Double(wholeH)))")
        XCTAssertEqual(Double(wholeRow), edge * Double(wholeH), accuracy: 2)

        // Area 1 across the edge.
        let r1 = CGRect(x: 0.25, y: edge - 0.2, width: 0.5, height: 0.4)
        let t0 = Date()
        s.send(Channel.viewport(generation: 1, rect: r1, size: (1600, 900)))
        let a1 = try wait(3, "ViewportApplied 1") { applied().last { $0.generation == 1 || $0.refused } }
        XCTAssertFalse(a1.refused, "the host refused zoom detail (see the VM log)")
        XCTAssertEqual(a1.generation, 1)
        let f1 = try wait(5, "a frame of area 1") { rec.counter.frame(marker: 1) }
        print("METRIC e2e zoom_detail_first_frame_ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        print("E2E zoom: area 1 applied \(a1.x),\(a1.y) \(a1.width)x\(a1.height) -> \(a1.widthPx)x\(a1.heightPx); frame \(f1.width)x\(f1.height)")
        XCTAssertEqual(Int(f1.width), Int(a1.widthPx))
        XCTAssertEqual(Int(f1.height), Int(a1.heightPx) + ViewportMarker.stripRows)
        let expected1 = (edge - Double(a1.y)) / Double(a1.height) * Double(a1.heightPx)
        let row1 = try XCTUnwrap(FrameCounter.firstBrightRow(f1, x: 0.5, to: Int(a1.heightPx)))
        print("E2E zoom: area 1 edge row \(row1), expected \(String(format: "%.1f", expected1))")
        // Within 1 point of the Mac's screen, in the area's pixels.
        let pxPerPt1 = Double(a1.heightPx) / (Double(a1.height) * size.h)
        XCTAssertEqual(Double(row1), expected1, accuracy: max(2, pxPerPt1 + 1))
        // More detail than the whole frame had there: the display's own pixels (Low caps
        // the area at 1280 wide, which half the display's 960 px fit in).
        let native = try XCTUnwrap(rec.displayList?.displays.first { $0.displayID == rec.displayList?.currentDisplayID })
        XCTAssertEqual(Double(a1.widthPx), Double(a1.width) * Double(native.widthPx), accuracy: 2)
        XCTAssertGreaterThan(Double(a1.widthPx) / Double(a1.width), Double(whole.width) * 1.4)

        // Pan: the same size, lower. Area frames always carry a marker; the edge moves up.
        let r2 = CGRect(x: 0.3, y: edge - 0.3, width: Double(a1.width), height: Double(a1.height))
        s.send(Channel.viewport(generation: 2, rect: r2, size: (Int(a1.widthPx), Int(a1.heightPx))))
        let a2 = try wait(3, "ViewportApplied 2") { applied().last { $0.generation == 2 } }
        XCTAssertEqual(a2.widthPx, a1.widthPx); XCTAssertEqual(a2.heightPx, a1.heightPx)
        let f2 = try wait(5, "a frame of area 2") { rec.counter.frame(marker: 2) }
        let expected2 = (edge - Double(a2.y)) / Double(a2.height) * Double(a2.heightPx)
        let row2 = try XCTUnwrap(FrameCounter.firstBrightRow(f2, x: 0.5, to: Int(a2.heightPx)))
        print("E2E zoom: area 2 edge row \(row2), expected \(String(format: "%.1f", expected2))")
        XCTAssertEqual(Double(row2), expected2, accuracy: max(2, pxPerPt1 + 1))
        let areaSized = rec.counter.decoded.filter { $0.width == Int(a1.widthPx) && $0.height == Int(a1.heightPx) + ViewportMarker.stripRows }
        XCTAssertTrue(areaSized.allSatisfy { $0.marker == 1 || $0.marker == 2 }, "every area frame is marked: \(Set(areaSized.map { $0.marker.map(String.init) ?? "none" }))")
        XCTAssertTrue(rec.counter.decoded.filter { $0.marker == nil }.allSatisfy { ($0.width == 1920 && $0.height == 1080) || ($0.width == Int(whole.width) && $0.height == Int(whole.height)) },
                      "unmarked frames are whole frames (Full or Low)")

        // A static screen still gets its area (one frame comes after the switch).
        pump(2)
        XCTAssertEqual(rec.phase, .live)

        // Back to the whole display.
        let before = rec.counter.decoded.count
        s.send(Channel.wholeDisplay)
        _ = try wait(3, "ViewportApplied 0") { applied().last { $0.generation == 0 } }
        try waitFor(5, "whole frames again") { rec.counter.decoded.dropFirst(before).contains { $0.marker == nil && $0.width == Int(whole.width) } }
        s.setQuality(.auto)
        s.end()
    }

    /// The privacy screen: the Mac's own screen is covered (opaque, then frosted) while the
    /// stream still shows the real screen; a click from the client goes through the cover;
    /// the cover goes when the client turns it off, and when the session ends.
    func test10b_privacyScreen() throws {
        let (s, rec) = try connect()
        XCTAssertEqual(rec.features?.privacyScreen, true, "on by default")
        _ = try agent.call(AgentAPI.Path.targetShow, as: TargetState.self)
        // The session wakes a display that an earlier session's end turned off again; VNC
        // shows black until it is lit.
        try waitFor(10, "the Mac's display is lit") { try self.vmScreenBrightness() > 20 }
        pump(1)
        let screenBefore = try vmScreenBrightness()
        let streamBefore = rec.counter.luma

        let t0 = Date()
        s.send(Channel.privacyScreen(.opaque))
        try waitFor(5, "the host reports the cover") { rec.hostStatus?.privacyScreen == .opaque }
        print("METRIC e2e privacy_cover_ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        try waitFor(3, "cover windows on the Mac") { try agent.call(AgentAPI.Path.farhand, as: FarhandState.self).privacyCovers >= 1 }
        pump(1.5)
        let screenCovered = try vmScreenBrightness()
        let streamCovered = rec.counter.luma
        print("METRIC e2e privacy_opaque vnc=\(Int(screenBefore))->\(Int(screenCovered)) stream=\(Int(streamBefore))->\(Int(streamCovered))")
        XCTAssertLessThan(screenCovered, 40, "the Mac's own screen is dark under the opaque cover")
        XCTAssertEqual(streamCovered, streamBefore, accuracy: 20, "the stream still shows the real screen")

        // A click from the client lands on the window under the cover.
        let target: TargetState = try agent.call(AgentAPI.Path.targetShow)
        try click(s, rec, at: target.pad.midX, target.pad.midY)
        let c = try wait(5, "click through the cover") { () -> Click? in
            (try agent.call(AgentAPI.Path.targetState) as TargetState).clicks.first
        }
        XCTAssertEqual(c.x, target.pad.midX, accuracy: 3)

        s.send(Channel.privacyScreen(.frosted))
        try waitFor(5, "frosted") { rec.hostStatus?.privacyScreen == .frosted }
        pump(1.5)
        print("METRIC e2e privacy_frosted vnc=\(Int(try vmScreenBrightness())) stream=\(Int(rec.counter.luma))")
        XCTAssertEqual(rec.counter.luma, streamBefore, accuracy: 20, "the stream still shows the real screen")

        s.send(Channel.privacyScreen(.off))
        try waitFor(5, "uncovered") { rec.hostStatus?.privacyScreen == .off }
        try waitFor(3, "cover windows gone") { try agent.call(AgentAPI.Path.farhand, as: FarhandState.self).privacyCovers == 0 }
        pump(1)
        XCTAssertEqual(try vmScreenBrightness(), screenBefore, accuracy: 25, "the Mac's screen is back")

        s.send(Channel.privacyScreen(.opaque))
        try waitFor(5, "covered again") { rec.hostStatus?.privacyScreen == .opaque }
        s.end()
        try waitFor(3, "the cover goes with the session") { try agent.call(AgentAPI.Path.farhand, as: FarhandState.self).privacyCovers == 0 }
    }

    /// End stops the session and the banner; the emergency shortcut ends one from the Mac.
    func test11_endAndHotkey() throws {
        var (s, rec) = try connect()
        try waitFor(5, "banner") { (try agent.call(AgentAPI.Path.farhand) as FarhandState).bannerVisible }
        let t0 = Date()
        s.end()
        try waitFor(3, "banner gone after End") { !(try agent.call(AgentAPI.Path.farhand) as FarhandState).bannerVisible }
        print("METRIC e2e end_to_banner_gone_ms=\(Int(Date().timeIntervalSince(t0) * 1000))")

        (s, rec) = try connect()
        try agent.post(AgentAPI.Path.hotkeyEnd)
        try waitFor(5, "session ended by ⌃⌥⌘.") { rec.isOver }
        if case .ended(let reason)? = rec.phase { XCTAssertEqual(reason, .hotkey) }
        try waitFor(3, "banner gone after the hotkey") { !(try agent.call(AgentAPI.Path.farhand) as FarhandState).bannerVisible }
        let menu: Texts = try agent.call(AgentAPI.Path.unpause)
        XCTAssertTrue(menu.texts.contains("Sharing Stopped") && menu.texts.contains { $0.hasPrefix("With the emergency shortcut") }, "the menu says why: \(menu.texts.prefix(3))")
        try waitFor(5, "host ready again after turning Pause off") {
            (try agent.call(AgentAPI.Path.menu) as Texts).texts.contains("Sharing On")
        }
        _ = s
    }

    /// Revoking on the Mac ends the live session and removes the Mac from the client's list.
    func test12_revoke() throws {
        let p = try requirePaired()
        let (_, rec) = try connect()
        let revoked: Names = try agent.call(AgentAPI.Path.revoke, Names(names: [Self.clientName]))
        XCTAssertEqual(revoked.names, [Self.clientName])
        try waitFor(5, "session ended by revoke") { rec.isOver }
        let hosts = try runBlocking { try await p.api.hosts() }
        XCTAssertFalse(hosts.contains { $0.deviceID == p.host.deviceID }, "a revoked client no longer sees the Mac")
        paired = nil
    }
}
