import AppKit
@testable import FarhandHost
import XCTest

/// Shared clipboard on the host: what gets sent when text is copied on the Mac.
/// Uses a private pasteboard, never the user's general one.
final class HostClipboardTests: XCTestCase {
    private var pb: NSPasteboard!
    private var watcher: HostClipboard!
    private let sent = Sent()

    final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.withLock { items.append(s) } }
        var all: [String] { lock.withLock { items } }
    }

    override func setUp() {
        pb = NSPasteboard(name: .init("farhand-test-\(UUID().uuidString)"))
        pb.clearContents()
        pb.setString("copied before the session", forType: .string)
        watcher = HostClipboard(pasteboard: pb, interval: 3600) // checked by hand below
        let sent = sent
        watcher.startWatching { sent.add($0) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05)) // startWatching notes the change count on main
    }

    override func tearDown() {
        watcher.stopWatching()
        pb.releaseGlobally()
    }

    private func copy(_ text: String, extra: [String] = []) {
        pb.clearContents()
        pb.declareTypes([.string] + extra.map { NSPasteboard.PasteboardType($0) }, owner: nil)
        pb.setString(text, forType: .string)
        for t in extra { pb.setData(Data(), forType: .init(t)) }
    }

    func testOnlyNewCopiesAreSent() {
        watcher.check()
        XCTAssertEqual(sent.all, [], "what was copied before the session stays")
        copy("hello from the Mac")
        watcher.check()
        watcher.check()
        XCTAssertEqual(sent.all, ["hello from the Mac"], "once per copy")
        copy("second")
        watcher.check()
        XCTAssertEqual(sent.all, ["hello from the Mac", "second"])
    }

    func testPasswordManagerItemsAreNeverSent() {
        for t in HostClipboard.privateTypes {
            copy("secret", extra: [t])
            watcher.check()
        }
        XCTAssertEqual(sent.all, [])
    }

    func testFileCopiesAreNotSentAsText() {
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "/tmp/report.pdf") as NSURL])
        watcher.check()
        XCTAssertEqual(sent.all, [])
    }

    func testTheHostsOwnWriteIsNotSentBack() {
        copy("from the client")
        HostClipboard.noteOwnWrite(pb)
        watcher.check()
        XCTAssertEqual(sent.all, [])
        copy("typed on the Mac afterwards")
        watcher.check()
        XCTAssertEqual(sent.all, ["typed on the Mac afterwards"])
    }

    func testNothingAfterStop() {
        watcher.stopWatching()
        copy("after the session")
        watcher.check()
        XCTAssertEqual(sent.all, [])
    }
}
