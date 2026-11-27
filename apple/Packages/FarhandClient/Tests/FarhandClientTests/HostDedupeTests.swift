import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

final class HostDedupeTests: XCTestCase {
    private func row(_ id: String, _ name: String, online: Bool? = false, seen: TimeInterval? = nil, paired: TimeInterval = 0, platform: Int = 1) -> ClientDirectory.HostRow {
        let peer = TrustedPeer(deviceID: id, ed25519: Data(), x25519: Data(), name: name, platform: platform,
                               pairedAt: Date(timeIntervalSince1970: paired))
        return .init(peer: peer, online: online, lastSeen: seen.map { Date(timeIntervalSince1970: $0) })
    }

    func testSameNameKeepsOnlineEntry() {
        let out = ClientDirectory.dedupedByName([row("a", "Studio Mac", seen: 900), row("b", "studio mac", online: true, seen: 100)])
        XCTAssertEqual(out.map(\.id), ["b"])
    }

    func testSameNameOfflineKeepsMostRecentlySeen() {
        let out = ClientDirectory.dedupedByName([row("a", "Headless Mac", seen: 100), row("x", "Other"), row("b", "Headless Mac", seen: 500)])
        XCTAssertEqual(out.map(\.id), ["x", "b"])
    }

    func testNeverSeenFallsBackToNewestPairing() {
        let out = ClientDirectory.dedupedByName([row("a", "Mac", online: nil, paired: 10), row("b", "Mac", online: nil, paired: 20)])
        XCTAssertEqual(out.map(\.id), ["b"])
    }

    func testDifferentPlatformsAreNotMerged() {
        let out = ClientDirectory.dedupedByName([row("a", "Mac", platform: 1), row("b", "Mac", platform: 2)])
        XCTAssertEqual(out.map(\.id), ["a", "b"])
    }
}
