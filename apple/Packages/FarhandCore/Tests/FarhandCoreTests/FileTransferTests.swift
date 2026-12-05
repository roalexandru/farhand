import CryptoKit
import Foundation
import XCTest
@testable import FarhandCore

/// Host side of file transfer for tests: a temp Downloads folder and a fake clipboard.
final class FakeFiles: HostFileProvider, @unchecked Sendable {
    let lock = NSLock()
    let dir: URL
    var blocked: String?
    var copied: HostCopiedItems = .nothing
    var clipboard: (Data, String)?
    var events: [FileTransferEvent] = []

    init() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("farhand-host-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func filesBlockedReason() -> String? { lock.withLock { blocked } }
    func incomingDirectory() -> URL? { dir }
    func copiedItems() -> HostCopiedItems { lock.withLock { copied } }
    func setClipboard(data: Data, mimeType: String) { lock.withLock { clipboard = (data, mimeType) } }
    func fileEvent(_ event: FileTransferEvent) { lock.withLock { events.append(event) } }
    var received: [URL] {
        lock.withLock { events.compactMap { if case .receivedFile(let u, _, _, _) = $0 { u } else { nil } } }
    }
}

final class FileNameTests: XCTestCase {
    func testSanitize() {
        XCTAssertEqual(FileName.sanitize("../../etc/passwd"), "passwd")
        XCTAssertEqual(FileName.sanitize("C:\\Users\\x\\report.pdf"), "report.pdf")
        XCTAssertEqual(FileName.sanitize(".hidden"), "hidden")
        XCTAssertEqual(FileName.sanitize("a\u{202E}gpj.exe"), "agpj.exe")
        XCTAssertEqual(FileName.sanitize(""), "File")
        XCTAssertEqual(FileName.sanitize("..."), "File")
        XCTAssertEqual(FileName.sanitize(String(repeating: "x", count: 500) + ".txt").count, FileName.maxLength)
        XCTAssertTrue(FileName.sanitize(String(repeating: "x", count: 500) + ".txt").hasSuffix(".txt"))
    }

    func testUnique() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("u-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(FileName.unique("a.txt", in: dir).lastPathComponent, "a.txt")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("a.txt").path, contents: Data())
        XCTAssertEqual(FileName.unique("a.txt", in: dir).lastPathComponent, "a 2.txt")
    }

    func testIDSpaces() {
        XCTAssertTrue(FileIDSpace.client.owns(1))
        XCTAssertFalse(FileIDSpace.client.owns(2))
        XCTAssertTrue(FileIDSpace.host.owns(2))
        XCTAssertFalse(FileIDSpace.host.owns(0))
    }
}

final class FileTransferLoopbackTests: LoopbackHarness {
    func tempFile(_ name: String, bytes: Int) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("farhand-src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        try data.write(to: url)
        return url
    }

    /// The owner's "Share clipboard with devices" for these sessions (on, as by default).
    let clipboard = FakeClipboard()

    override func setUp() {
        super.setUp()
        HostService.fileRequestInterval = 0   // the tests ask several times in a row
    }

    override func tearDown() {
        HostService.fileRequestInterval = 1
        super.tearDown()
    }

    func liveRig(files: FakeFiles) -> Rig {
        let rig = makeRig()
        rig.host.files = files
        rig.host.clipboard = clipboard
        let clientDir = FileManager.default.temporaryDirectory.appendingPathComponent("farhand-client-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: clientDir, withIntermediateDirectories: true)
        rig.client.incomingDirectory = clientDir
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.channelsAreOpen }
        return rig
    }

    func features(_ rig: Rig) -> FHHostFeatures? {
        rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .hostFeatures(let f)? = $0.kind { f } else { nil } }.last }
    }

    func testFilesBothWaysAndClipboard() throws {
        let files = FakeFiles()
        let rig = liveRig(files: files)
        waitUntil(3, "features") { self.features(rig) != nil }
        XCTAssertEqual(features(rig)?.files, true)
        XCTAssertEqual(features(rig)?.displaySelect, true)

        // Client -> host: two files, one of several chunks.
        let big = try tempFile("Big file.bin", bytes: 3 * 1024 * 1024 + 123)
        let small = try tempFile("note.txt", bytes: 10)
        let t0 = Date()
        rig.client.sendFiles([big, small])
        waitUntil(15, "host received both") { files.received.count == 2 }
        waitUntil(3, "sender told both were kept") { rig.clientRec.events.filter { if case .sent = $0 { true } else { false } }.count == 2 }
        let mbps = Double(3 * 8 * 1024 * 1024) / Date().timeIntervalSince(t0) / 1_000_000
        print("METRIC files loopback upload_mbit_s=\(Int(mbps))")
        XCTAssertEqual(Set(files.received.map(\.lastPathComponent)), ["Big file.bin", "note.txt"])
        for u in files.received {
            let src = u.lastPathComponent == "note.txt" ? small : big
            XCTAssertEqual(try Data(contentsOf: u), try Data(contentsOf: src))
        }
        // No partial files left behind.
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: files.dir.path).contains { $0.hasSuffix(".part") })
        // Quarantined like a browser download, so Gatekeeper checks it before it first opens.
        for u in files.received {
            let q = try u.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
            XCTAssertEqual(q?[kLSQuarantineAgentNameKey as String] as? String, "Farhand", u.lastPathComponent)
        }

        // Host -> client: copied files.
        let fromMac = try tempFile("from mac.pdf", bytes: 200_000)
        files.lock.withLock { files.copied = .files([fromMac]) }
        rig.client.requestHostClipboard()
        waitUntil(10, "client received") { rig.clientRec.events.contains { if case .receivedFile = $0 { true } else { false } } }
        let got = rig.clientRec.events.compactMap { if case .receivedFile(let u, _, _, _) = $0 { u } else { nil } }.first!
        XCTAssertEqual(got.lastPathComponent, "from mac.pdf")
        XCTAssertEqual(try Data(contentsOf: got), try Data(contentsOf: fromMac))

        // Host -> client: several copied files, one answer. Each offer after the first is
        // accepted as the next file of that answer.
        let one = try tempFile("one.bin", bytes: 150_000), two = try tempFile("two.bin", bytes: 90_000)
        files.lock.withLock { files.copied = .files([one, two]) }
        rig.client.requestHostClipboard()
        waitUntil(10, "client received both") {
            rig.clientRec.events.filter { if case .receivedFile = $0 { true } else { false } }.count == 3
        }

        // Host -> client: a copied image goes to the clipboard, text as Clipboard.
        let png = Data([0x89, 0x50, 0x4E, 0x47] + [UInt8](repeating: 7, count: 100_000))
        files.lock.withLock { files.copied = .image(png, mimeType: "image/png") }
        rig.client.requestHostClipboard()
        waitUntil(10, "clipboard image") { rig.clientRec.events.contains { if case .receivedClipboard(let d, "image/png") = $0 { d == png } else { false } } }
        files.lock.withLock { files.copied = .text("hello from the Mac") }
        rig.client.requestHostClipboard()
        waitUntil(5, "clipboard text") {
            rig.clientRec.lock.withLock { rig.clientRec.messages.contains { if case .clipboard(let c)? = $0.kind { c.text == "hello from the Mac" } else { false } } }
        }
        files.lock.withLock { files.copied = .nothing }
        rig.client.requestHostClipboard()
        waitUntil(5, "notice") { rig.clientRec.events.contains { if case .notice = $0 { true } else { false } } }

        // Client -> host clipboard image.
        rig.client.sendClipboard(png, name: "Clipboard.png", mimeType: "image/png")
        waitUntil(5, "host clipboard") { files.lock.withLock { files.clipboard?.0 == png } }

        // Display list and switching.
        waitUntil(3, "display list") {
            rig.clientRec.lock.withLock { rig.clientRec.messages.contains { if case .displayList(let l)? = $0.kind { l.displays.count == 2 } else { false } } }
        }
        rig.client.selectDisplay(2)
        waitUntil(3, "display selected") { rig.media.lock.withLock { rig.media.selectedDisplays } == [2] }
        rig.client.end()
    }

    func testResolutionRequestsReachTheHostOnlyWhenAllowed() throws {
        let files = FakeFiles()   // held here: the host keeps its providers weakly
        let rig = liveRig(files: files)
        waitUntil(3, "features") { self.features(rig) != nil }
        XCTAssertEqual(features(rig)?.resolution, true)
        var mode = FHDisplayMode()
        mode.widthPt = 1280; mode.heightPt = 800; mode.hidpi = true
        rig.client.setResolution(mode)
        rig.client.setResolution(FHDisplayMode())
        waitUntil(3, "host asked twice") { rig.media.lock.withLock { rig.media.resolutions.count } == 2 }
        XCTAssertEqual(rig.media.lock.withLock { rig.media.resolutions }, [mode, FHDisplayMode()])

        // The owner turns it off: the client is told, the display is put back, and
        // later requests are ignored.
        rig.media.lock.withLock { rig.media.allowResolution = false }
        rig.host.resolutionSettingChanged()
        waitUntil(3, "feature off") { self.features(rig)?.resolution == false }
        XCTAssertEqual(rig.media.lock.withLock { rig.media.resolutions.last }, FHDisplayMode(), "restored")
        let before = rig.media.lock.withLock { rig.media.resolutions.count }
        rig.client.setResolution(mode)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(rig.media.lock.withLock { rig.media.resolutions.count }, before)
        rig.client.end()
    }

    func testRefusedWhenFileTransferIsOff() throws {
        let files = FakeFiles()
        files.blocked = "File transfer is turned off on this Mac."
        let rig = liveRig(files: files)
        waitUntil(3, "features") { self.features(rig) != nil }
        XCTAssertEqual(features(rig)?.files, false)
        rig.client.sendFiles([try tempFile("x.bin", bytes: 500_000)])
        waitUntil(5, "refused") {
            rig.clientRec.events.contains { if case .failed(_, let why, .sending, true) = $0 { why.contains("turned off") } else { false } }
        }
        XCTAssertTrue(files.received.isEmpty)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: files.dir.path).contains { $0.hasSuffix(".part") })
        rig.client.end()
    }

    /// A terminal-only session gets no file transfer, as it gets no clipboard: offers and
    /// requests are ignored and HostFeatures says so.
    func testTerminalOnlySessionHasNoFiles() throws {
        let files = FakeFiles()
        let rig = makeRig()
        rig.host.files = files
        rig.client.options.terminalOnly = true
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.channelsAreOpen }
        waitUntil(3, "features") { self.features(rig) != nil }
        XCTAssertEqual(features(rig)?.files, false)
        files.lock.withLock { files.copied = .text("secret") }
        rig.client.requestHostClipboard()
        rig.client.sendFiles([try tempFile("x.bin", bytes: 1000)])
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertTrue(files.received.isEmpty)
        XCTAssertFalse(rig.clientRec.lock.withLock { rig.clientRec.messages.contains { if case .clipboard? = $0.kind { true } else { false } } })
        rig.client.end()
    }

    /// Ending the session mid-transfer deletes the partial file on the host.
    func testSessionEndDropsPartialFile() throws {
        let files = FakeFiles()
        let rig = liveRig(files: files)
        rig.client.sendFiles([try tempFile("huge.bin", bytes: 64 * 1024 * 1024)])
        waitUntil(5, "receiving") { files.lock.withLock { files.events.contains { if case .progress(let p) = $0 { p.done > 0 } else { false } } } }
        rig.host.endSessionNow(reason: .user)
        waitUntil(3, "host idle") { rig.host.sessionPhase == .idle }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.dir.path), [])
    }
}
