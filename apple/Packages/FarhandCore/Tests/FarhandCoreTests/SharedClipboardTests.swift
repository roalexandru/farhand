@testable import FarhandCore
import XCTest

/// Stands in for the Mac's pasteboard watcher: `copy` is "text copied on the Mac".
final class FakeClipboard: HostClipboardProvider, @unchecked Sendable {
    let lock = NSLock()
    var allowed = true
    var watching = false
    var starts = 0
    private var copied: (@Sendable (String) -> Void)?

    var sharingAllowed: Bool { lock.withLock { allowed } }
    func startWatching(_ copied: @escaping @Sendable (String) -> Void) {
        lock.withLock { self.copied = copied; watching = true; starts += 1 }
    }
    func stopWatching() { lock.withLock { copied = nil; watching = false } }
    func copy(_ text: String) { lock.withLock { copied }?(text) }
}

/// Shared clipboard over a real loopback session (README §6, Shared clipboard).
final class SharedClipboardTests: LoopbackHarness {
    private func rig(clipboard: FakeClipboard, sync: Bool, terminalOnly: Bool = false) -> Rig {
        let rig = makeRig()
        rig.host.clipboard = clipboard
        rig.client.options.clipboardSync = sync
        rig.client.options.terminalOnly = terminalOnly
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.channelsAreOpen }
        return rig
    }

    private func features(_ rig: Rig) -> FHHostFeatures? {
        rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .hostFeatures(let f)? = $0.kind { f } else { nil } }.last }
    }

    private func clipboards(_ rig: Rig) -> [String] {
        rig.clientRec.lock.withLock { rig.clientRec.messages.compactMap { if case .clipboard(let c)? = $0.kind { c.text } else { nil } } }
    }

    func testCopiesOnTheMacReachTheClientThatAskedUntilTheSessionEnds() {
        let cb = FakeClipboard()
        let rig = rig(clipboard: cb, sync: true)
        waitUntil(3, "features") { self.features(rig)?.clipboardSync == true }
        waitUntil(3, "watching") { cb.lock.withLock { cb.watching } }
        cb.copy("copied on the Mac ✓")
        waitUntil(3, "client got it") { self.clipboards(rig) == ["copied on the Mac ✓"] }
        rig.client.end()
        waitUntil(3, "stopped at the end") { !cb.lock.withLock { cb.watching } }
    }

    func testNothingWithoutTheClientsRequest() {
        let cb = FakeClipboard()
        let rig = rig(clipboard: cb, sync: false)
        waitUntil(3, "features") { self.features(rig) != nil }
        XCTAssertEqual(features(rig)?.clipboardSync, false)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(cb.lock.withLock { cb.starts }, 0)
        cb.copy("not asked for")
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(clipboards(rig), [])
        rig.client.end()
    }

    func testTheOwnersSettingStopsAndRestartsIt() {
        let cb = FakeClipboard()
        let rig = rig(clipboard: cb, sync: true)
        waitUntil(3, "watching") { cb.lock.withLock { cb.watching } }
        cb.lock.withLock { cb.allowed = false }
        rig.host.clipboardSettingChanged()
        waitUntil(3, "told the client") { self.features(rig)?.clipboardSync == false }
        XCTAssertFalse(cb.lock.withLock { cb.watching })
        cb.copy("after it was turned off")
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(clipboards(rig), [])
        cb.lock.withLock { cb.allowed = true }
        rig.host.clipboardSettingChanged()
        waitUntil(3, "back on") { self.features(rig)?.clipboardSync == true && cb.lock.withLock { cb.watching } }
        cb.copy("on again")
        waitUntil(3, "client got it") { self.clipboards(rig) == ["on again"] }
        rig.client.end()
    }

    func testNeverInATerminalOnlySession() {
        let cb = FakeClipboard()
        let rig = rig(clipboard: cb, sync: true, terminalOnly: true)
        waitUntil(3, "features") { self.features(rig) != nil }
        XCTAssertEqual(features(rig)?.clipboardSync, false)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(cb.lock.withLock { cb.starts }, 0)
        rig.client.end()
    }
}
