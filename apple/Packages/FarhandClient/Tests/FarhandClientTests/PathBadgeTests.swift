import FarhandCore
@testable import FarhandClient
import XCTest

final class PathBadgeTests: XCTestCase {
    func testShownOnlyWhenThePathIsWorthMentioning() {
        XCTAssertFalse(PathBadge.isShown(.unknown))
        XCTAssertFalse(PathBadge.isShown(.lan), "same network is the normal case")
        for r in [SessionStats.Route.ipv6, .router, .internet, .relay] { XCTAssertTrue(PathBadge.isShown(r), r.rawValue) }
        XCTAssertEqual(SessionStats.Route.relay.label, "Relayed")
        XCTAssertEqual(SessionStats.Route.ipv6.label, "Direct · IPv6")
    }
}
