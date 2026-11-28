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
