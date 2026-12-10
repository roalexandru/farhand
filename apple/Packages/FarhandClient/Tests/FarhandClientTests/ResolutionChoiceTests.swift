import CoreGraphics
@testable import FarhandClient
import FarhandCore
import XCTest

final class ResolutionChoiceTests: XCTestCase {
    private func m(_ w: UInt32, _ h: UInt32, hidpi: Bool = true) -> FHDisplayMode {
        var x = FHDisplayMode()
        x.widthPt = w; x.heightPt = h; x.hidpi = hidpi
        return x
    }

    /// A 16:10 MacBook-style list plus a few 16:9 modes, largest first like the host sends.
    private lazy var modes = [m(2560, 1600), m(1920, 1080, hidpi: false), m(1680, 1050), m(1440, 900),
                              m(1280, 800), m(1280, 720), m(1024, 640), m(1024, 576)]

    func testStoredFormRoundTrips() {
        for c: ResolutionChoice in [.host, .fit, .mode(width: 1280, height: 800, hidpi: true), .mode(width: 1920, height: 1080, hidpi: false)] {
            XCTAssertEqual(ResolutionChoice(stored: c.stored), c, c.stored)
        }
        XCTAssertEqual(ResolutionChoice(stored: nil), .host, "default: the Mac's own")
        XCTAssertEqual(ResolutionChoice(stored: "garbage"), .host)
        XCTAssertEqual(ResolutionChoice(stored: "0x0"), .host)
    }

    func testSavedPerHost() {
        let d = UserDefaults(suiteName: "ResolutionChoiceTests-\(UUID().uuidString)")!
        ResolutionChoice.fit.save(hostID: "a", defaults: d)
        XCTAssertEqual(ResolutionChoice.load(hostID: "a", defaults: d), .fit)
        XCTAssertEqual(ResolutionChoice.load(hostID: "b", defaults: d), .host)
        ResolutionChoice.host.save(hostID: "a", defaults: d)
        XCTAssertEqual(ResolutionChoice.load(hostID: "a", defaults: d), .host)
    }

    func testHostSendsNothing() {
        XCTAssertNil(ResolutionChoice.host.wanted(from: modes, fit: CGSize(width: 800, height: 600)))
    }

    func testFitPicksTheShapeThenTheSize() {
        // iPhone in landscape (19.5:9): the widest shape on offer, 16:9, at the smallest
        // usable width.
        XCTAssertEqual(ResolutionChoice.bestFit(modes, for: CGSize(width: 874, height: 402)), m(1024, 576))
        // The same phone held upright is matched as if turned sideways.
        XCTAssertEqual(ResolutionChoice.bestFit(modes, for: CGSize(width: 402, height: 874)), m(1024, 576))
        // An iPad (about 4:3 -> 16:10 is closest), sized near its own width.
        XCTAssertEqual(ResolutionChoice.bestFit(modes, for: CGSize(width: 1180, height: 820)), m(1280, 800))
        // A big 16:10 Mac window.
        XCTAssertEqual(ResolutionChoice.bestFit(modes, for: CGSize(width: 1700, height: 1060)), m(1680, 1050))
        XCTAssertNil(ResolutionChoice.bestFit([], for: CGSize(width: 800, height: 600)))
        XCTAssertNil(ResolutionChoice.bestFit(modes, for: .zero))
    }

    /// A 5K Studio Display's list (16:9 only).
    private lazy var studio = [m(2560, 1440), m(2304, 1296), m(2048, 1152), m(1920, 1080), m(1600, 900),
                               m(1280, 720), m(1024, 576)]

    func testFitOnALargeThreeTimesScreenMatchesItsPixels() {
        // An open iPhone Duo: 951×669 pt at 3x (the iOS 27.3 simulator's 2853×2007 px).
        // Its width in points with 2 pixels per point would be enlarged 1.5 times; Fit
        // aims for 1.5 times the width instead: 1280×720 = 2560 px on 2853.
        let duo = CGSize(width: 951, height: 669)
        XCTAssertEqual(ResolutionChoice.fitTargetWidth(for: duo, scale: 3), 1426.5)
        XCTAssertEqual(ResolutionChoice.bestFit(studio, for: duo, scale: 3), m(1280, 720))
        XCTAssertEqual(ResolutionChoice.bestFit(studio, for: CGSize(width: 669, height: 951), scale: 3), m(1280, 720), "held upright")
        XCTAssertEqual(ResolutionChoice.bestFit(studio, for: CGSize(width: 951, height: 620), scale: 3), m(1280, 720), "less the safe areas")
        XCTAssertEqual(ResolutionChoice.fit.wanted(from: studio, fit: duo, scale: 3), m(1280, 720))
        // The same size at 2x (an iPad) keeps its width in points.
        XCTAssertEqual(ResolutionChoice.bestFit(studio, for: duo, scale: 2), m(1024, 576))
        // A phone at 3x is unchanged: Mac text stays near the phone's own size.
        XCTAssertEqual(ResolutionChoice.fitTargetWidth(for: CGSize(width: 956, height: 440), scale: 3), 1024)
        XCTAssertEqual(ResolutionChoice.bestFit(studio, for: CGSize(width: 874, height: 402), scale: 3), m(1024, 576))
        // The Duo closed (outer screen, 678×466 pt) is a phone.
        XCTAssertEqual(ResolutionChoice.bestFit(studio, for: CGSize(width: 678, height: 466), scale: 3), m(1024, 576))
    }

    func testFitSkipsLowResolutionModesOfAnotherShape() {
        // A MacBook-style list that also offers 4:3 and 5:4 modes at 1x only. The open Duo
        // (1.42:1) is closest to 4:3, but 1024×768 at 1x is 1024 px for a 2853 px screen.
        let list = [m(1710, 1112), m(1470, 956), m(1280, 1024, hidpi: false), m(1280, 832),
                    m(1024, 768, hidpi: false), m(1024, 665), m(800, 600, hidpi: false)]
        let duo = CGSize(width: 951, height: 669)
        XCTAssertEqual(ResolutionChoice.bestFit(list, for: duo, scale: 3), m(1470, 956))
        // An iPad likewise keeps a sharp mode.
        XCTAssertEqual(ResolutionChoice.bestFit(list, for: CGSize(width: 1180, height: 820)), m(1280, 832))
        // A 4:3 mode drawn at 2x is sharp enough to be considered; 16:10 is close enough in
        // shape that the size nearer the target still decides.
        XCTAssertEqual(ResolutionChoice.bestFit(list + [m(1024, 768)], for: duo, scale: 3), m(1470, 956))
        XCTAssertEqual(ResolutionChoice.bestFit([m(1920, 1080), m(1024, 768)], for: duo, scale: 3), m(1024, 768))
        // A plain 1x monitor: every mode is 1x, so the sharpness floor is its own widest.
        let plain = [m(1920, 1080, hidpi: false), m(1680, 1050, hidpi: false), m(1600, 1200, hidpi: false),
                     m(1280, 1024, hidpi: false), m(1024, 768, hidpi: false)]
        XCTAssertEqual(ResolutionChoice.bestFit(plain, for: duo, scale: 3), m(1600, 1200, hidpi: false))
        // Only low-resolution modes: still picks one.
        XCTAssertEqual(ResolutionChoice.bestFit([m(1024, 768, hidpi: false), m(800, 600, hidpi: false)], for: duo, scale: 3),
                       m(1024, 768, hidpi: false))
    }

    func testExactModeOrSameSize() {
        XCTAssertEqual(ResolutionChoice.mode(width: 1440, height: 900, hidpi: true).wanted(from: modes, fit: .zero), m(1440, 900))
        // Offered only at another density: still that size.
        XCTAssertEqual(ResolutionChoice.mode(width: 1920, height: 1080, hidpi: true).wanted(from: modes, fit: .zero), m(1920, 1080, hidpi: false))
        // Not offered by this display: nothing.
        XCTAssertNil(ResolutionChoice.mode(width: 3000, height: 2000, hidpi: true).wanted(from: modes, fit: .zero))
    }
}
