import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

final class HostStatusTests: XCTestCase {
    private func hosts(_ json: String) throws -> [RemoteHost] {
        try JSONDecoder().decode([RemoteHost].self, from: Data(json.utf8))
    }

    func testListedHostsTakeServerStatus() throws {
        var online: [String: (Bool, Date?)] = [:]
        let list = try hosts(#"[{"device_id":"a","name":"A","platform":"PLATFORM_MACOS","online":true,"last_seen_ms":1795000000000,"ed25519_public":""}]"#)
        ClientDirectory.merge(list, pairedIDs: ["a"], into: &online)
        XCTAssertEqual(online["a"]?.0, true)
        XCTAssertEqual(online["a"]?.1, Date(timeIntervalSince1970: 1_795_000_000))
    }

    /// A paired Mac the server doesn't return must not stay on "Checking…" forever.
    func testUnlistedPairedHostShowsOffline() throws {
        var online: [String: (Bool, Date?)] = ["b": (true, Date(timeIntervalSince1970: 10))]
        ClientDirectory.merge([], pairedIDs: ["b", "c"], into: &online)
        XCTAssertEqual(online["b"]?.0, false)
        XCTAssertEqual(online["b"]?.1, Date(timeIntervalSince1970: 10), "keeps the last time we saw it")
        XCTAssertEqual(online["c"]?.0, false)
        XCTAssertNil(online["c"]?.1)
    }

    func testZeroLastSeenIsNil() throws {
        var online: [String: (Bool, Date?)] = [:]
        let list = try hosts(#"[{"device_id":"a","name":"A","platform":"PLATFORM_MACOS","online":false,"last_seen_ms":0,"ed25519_public":""}]"#)
        ClientDirectory.merge(list, pairedIDs: ["a"], into: &online)
        XCTAssertEqual(online["a"]?.0, false)
        XCTAssertNil(online["a"]?.1)
    }
}
