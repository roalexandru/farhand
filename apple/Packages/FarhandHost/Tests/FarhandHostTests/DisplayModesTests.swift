import CoreGraphics
import FarhandCore
@testable import FarhandHost
import XCTest

final class DisplayModesTests: XCTestCase {
    private func mode(_ w: Int, _ h: Int, scale: Int = 2, hz: Double = 60, usable: Bool = true) -> DisplayModes.Mode {
        .init(widthPt: w, heightPt: h, pixelWidth: w * scale, pixelHeight: h * scale, refreshRate: hz, usableForDesktop: usable)
    }

    func testOnePerPointSizeLargestFirstPreferringHiDPI() {
        let all = [
            mode(1280, 800, scale: 1), mode(1280, 800, scale: 2),
            mode(1920, 1080, scale: 1),
            mode(1024, 640, scale: 2, hz: 30), mode(1024, 640, scale: 2, hz: 60),
            mode(640, 480, scale: 1),                 // too small to be useful
            mode(1440, 900, usable: false),           // not for the desktop
        ]
        let c = DisplayModes.choices(all, currentRefresh: 60)
        XCTAssertEqual(c.map { "\($0.widthPt)x\($0.heightPt)" }, ["1920x1080", "1280x800", "1024x640"])
        XCTAssertTrue(c[1].hidpi, "the HiDPI variant wins for the same point size")
        XCTAssertFalse(c[0].hidpi)
        XCTAssertEqual(c[2].refreshRate, 60, "the refresh rate closest to the current one")
    }

    func testMatchOnlyListedModes() {
        let c = DisplayModes.choices([mode(1280, 800), mode(1920, 1080, scale: 1)], currentRefresh: 60)
        var want = FHDisplayMode()
        want.widthPt = 1280; want.heightPt = 800; want.hidpi = true
        XCTAssertEqual(DisplayModes.match(want, in: c)?.widthPt, 1280)
        want.hidpi = false
        XCTAssertNil(DisplayModes.match(want, in: c), "not offered at low resolution")
        want.widthPt = 5000; want.heightPt = 5000; want.hidpi = true
        XCTAssertNil(DisplayModes.match(want, in: c))
    }

    func testWireForm() {
        let w = mode(1512, 982).wire
        XCTAssertEqual([w.widthPt, w.heightPt], [1512, 982])
        XCTAssertTrue(w.hidpi)
    }

    /// Reads (never changes) this Mac's main display modes.
    func testListsThisMacsModes() throws {
        let list = DisplayModes.list(CGMainDisplayID())
        try XCTSkipIf(list.isEmpty, "no display modes here (headless)")
        XCTAssertEqual(list, list.sorted { $0.widthPt != $1.widthPt ? $0.widthPt > $1.widthPt : $0.heightPt > $1.heightPt })
        XCTAssertTrue(list.allSatisfy { $0.widthPt >= UInt32(DisplayModes.minWidthPt) })
    }
}

/// A fake display for ResolutionKeeper: an ID that can change, a UUID that doesn't.
private final class FakeDisplays: @unchecked Sendable {
    var id: CGDirectDisplayID? = 7          // nil: unplugged
    let uuid = "U-1"
    var mode: DisplayModes.Mode
    var permanent: DisplayModes.Mode
    var permanentWorks = true               // does CGRestorePermanentDisplayConfiguration revert?
    var exactWorks = true
    var exactCalls = 0

    init(_ m: DisplayModes.Mode) { mode = m; permanent = m }

    var env: ResolutionKeeper.Env {
        .init(uuid: { [unowned self] d in d == self.id ? self.uuid : nil },
              display: { [unowned self] u in u == self.uuid ? self.id : nil },
              current: { [unowned self] d in d == self.id ? self.mode : nil },
              applyExact: { [unowned self] m, d in
                  self.exactCalls += 1
                  guard d == self.id, self.exactWorks else { return false }
                  self.mode = m
                  return true
              },
              restorePermanent: { [unowned self] in if self.permanentWorks { self.mode = self.permanent } })
    }
}

final class ResolutionKeeperTests: XCTestCase {
    private let own = DisplayModes.Mode(widthPt: 5120, heightPt: 1440, pixelWidth: 5120, pixelHeight: 1440, refreshRate: 120, usableForDesktop: true)
    private let fit = DisplayModes.Mode(widthPt: 1024, heightPt: 768, pixelWidth: 1024, pixelHeight: 768, refreshRate: 60, usableForDesktop: true)
    private let half = DisplayModes.Mode(widthPt: 2560, heightPt: 720, pixelWidth: 5120, pixelHeight: 1440, refreshRate: 120, usableForDesktop: true)

    private func switched(_ f: FakeDisplays, _ k: ResolutionKeeper, to m: DisplayModes.Mode) {
        k.willChange(f.id!)
        f.mode = m
    }

    func testRestoresTheOwnersMode() {
        let f = FakeDisplays(own), k = ResolutionKeeper(env: f.env)
        XCTAssertEqual(k.restore(), .nothing)
        switched(f, k, to: fit)
        XCTAssertTrue(k.isChanged(7))
        XCTAssertEqual(k.restore(), .restored)
        XCTAssertEqual(f.mode, own)
        XCTAssertFalse(k.isChanged(7))
        XCTAssertEqual(f.exactCalls, 0, "macOS put it back by itself")
    }

    /// The reported bug: macOS left the monitor at the client's mode. The owner's mode is
    /// then set explicitly.
    func testSetsTheModeWhenMacOSDoesNotRevert() {
        let f = FakeDisplays(own), k = ResolutionKeeper(env: f.env)
        f.permanentWorks = false
        switched(f, k, to: fit)
        XCTAssertEqual(k.restore(), .restored)
        XCTAssertEqual(f.mode, own)
        XCTAssertEqual(f.exactCalls, 1)
    }

    func testFailureKeepsItMarkedChanged() {
        let f = FakeDisplays(own), k = ResolutionKeeper(env: f.env)
        f.permanentWorks = false; f.exactWorks = false
        switched(f, k, to: fit)
        XCTAssertEqual(k.restore(), .failed)
        XCTAssertTrue(k.isChanged(7), "the client still sees it changed, and a later restore tries again")
        f.exactWorks = true
        XCTAssertEqual(k.restore(), .restored)
        XCTAssertEqual(f.mode, own)
    }

    func testSecondSwitchStillGoesBackToTheOwnersMode() {
        let f = FakeDisplays(own), k = ResolutionKeeper(env: f.env)
        f.permanentWorks = false
        switched(f, k, to: fit)
        switched(f, k, to: half)
        XCTAssertEqual(k.changed.map(\.original), [own])
        XCTAssertEqual(k.restore(), .restored)
        XCTAssertEqual(f.mode, own)
    }

    /// A monitor that drops off while switching modes may come back under a new ID.
    func testFollowsTheDisplayToANewID() {
        let f = FakeDisplays(own), k = ResolutionKeeper(env: f.env)
        f.permanentWorks = false
        switched(f, k, to: fit)
        f.id = 9
        XCTAssertTrue(k.isChanged(9), "same UUID")
        XCTAssertEqual(k.restore(), .restored)
        XCTAssertEqual(f.mode, own)
    }

    /// Review finding: a monitor offline for a moment right after the restore used to
    /// count as restored, the record went, and it came back at the client's mode.
    func testOfflineDisplayIsRestoredWhenItComesBack() {
        let f = FakeDisplays(own), k = ResolutionKeeper(env: f.env)
        f.permanentWorks = false
        switched(f, k, to: fit)
        f.id = nil
        XCTAssertEqual(k.restore(), .pending)
        XCTAssertEqual(k.changed.count, 1, "kept for a retry")
        f.id = 9
        k.willChange(9)     // a new session switching it again keeps the owner's mode
        XCTAssertEqual(k.changed.map(\.original), [own])
        XCTAssertEqual(k.restore(), .restored)
        XCTAssertEqual(f.mode, own)
        XCTAssertFalse(k.hasChanges)
    }

    /// Review finding: switching a second display overwrote the first one's record.
    func testEachSwitchedDisplayIsRestored() {
        var modes: [CGDirectDisplayID: DisplayModes.Mode] = [1: own, 2: own]
        let originals = modes
        let k = ResolutionKeeper(env: .init(
            uuid: { "U-\($0)" }, display: { u in CGDirectDisplayID(u.dropFirst(2)) },
            current: { modes[$0] }, applyExact: { m, d in modes[d] = m; return true },
            restorePermanent: {}))
        XCTAssertTrue(k.willChange(1)); modes[1] = fit
        XCTAssertTrue(k.willChange(2)); modes[2] = half
        XCTAssertFalse(k.willChange(1), "already noted")
        XCTAssertTrue(k.isChanged(1) && k.isChanged(2))
        k.forget(2)
        XCTAssertFalse(k.isChanged(2), "forget drops only that display")
        XCTAssertTrue(k.isChanged(1))
        XCTAssertEqual(k.restore(), .restored)
        XCTAssertEqual(modes[1], originals[1])
    }

    func testForgetDropsANoteForASwitchThatFailed() {
        let f = FakeDisplays(own), k = ResolutionKeeper(env: f.env)
        XCTAssertTrue(k.willChange(7))
        k.forget(7)
        XCTAssertFalse(k.isChanged(7))
        XCTAssertEqual(k.restore(), .nothing)
    }

    /// Reads (never changes) this Mac's main display: its UUID finds it again.
    func testUUIDRoundTripOnThisMac() throws {
        let main = CGMainDisplayID()
        let uuid = try XCTUnwrap(DisplayModes.uuid(main))
        XCTAssertEqual(DisplayModes.display(uuid: uuid), main)
        XCTAssertNotNil(DisplayModes.current(main))
    }
}

