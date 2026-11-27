import XCTest
@testable import FarhandCore

final class IdleInstallGateTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testInstallsOnlyAfterTheQuietPeriod() {
        var g = IdleInstallGate(quietPeriod: 120)
        XCTAssertFalse(g.shouldInstall(.init(), now: t0))
        XCTAssertFalse(g.shouldInstall(.init(), now: t0 + 119))
        XCTAssertTrue(g.shouldInstall(.init(), now: t0 + 120))
    }

    func testAnyActivityRestartsTheQuietPeriod() {
        var g = IdleInstallGate(quietPeriod: 120)
        XCTAssertFalse(g.shouldInstall(.init(), now: t0))
        XCTAssertFalse(g.shouldInstall(.init(hostingSession: true), now: t0 + 100))
        XCTAssertFalse(g.shouldInstall(.init(), now: t0 + 130))   // idle again only since +130
        XCTAssertFalse(g.shouldInstall(.init(), now: t0 + 249))
        XCTAssertTrue(g.shouldInstall(.init(), now: t0 + 250))
    }

    func testEveryKindOfActivityCountsAsBusy() {
        let busy: [IdleInstallGate.Activity] = [
            .init(hostingSession: true), .init(terminalSession: true), .init(pairing: true),
            .init(windowsOpen: true), .init(guideOpen: true),
        ]
        for a in busy {
            XCTAssertTrue(a.isBusy, "\(a)")
            var g = IdleInstallGate(quietPeriod: 0)
            XCTAssertFalse(g.shouldInstall(a, now: t0), "\(a)")
        }
        XCTAssertFalse(IdleInstallGate.Activity().isBusy)
    }
}
