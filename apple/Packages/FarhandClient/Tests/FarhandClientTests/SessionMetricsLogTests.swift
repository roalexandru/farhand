import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

final class SessionMetricsLogTests: XCTestCase {
    override func setUp() {
        SessionMetricsLog.url = FileManager.default.temporaryDirectory.appendingPathComponent("metrics-\(UUID()).jsonl")
    }

    private func lines() throws -> [[String: Any]] {
        SessionMetricsLog.flush()
        let text = try String(contentsOf: SessionMetricsLog.url, encoding: .utf8)
        return try text.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
    }

    func testRecordsJSONLines() throws {
        SessionMetricsLog.record("first_frame", ["ms": 412.0, "host": "Mac"])
        var s = SessionStats()
        s.path = .relayed
        s.fps = 59.94
        s.width = 1920; s.height = 1080
        SessionMetricsLog.record("stats", SessionMetricsLog.fields(s))
        let l = try lines()
        XCTAssertEqual(l.count, 2)
        XCTAssertEqual(l[0]["event"] as? String, "first_frame")
        XCTAssertEqual(l[0]["ms"] as? Double, 412)
        XCTAssertNotNil(l[0]["t"])
        XCTAssertEqual(l[1]["path"] as? String, "relayed")
        XCTAssertEqual(l[1]["size"] as? String, "1920x1080")
        XCTAssertEqual(l[1]["fps"] as? Double, 59.9)
    }

    func testCapsFileSizeOnLineBoundary() throws {
        let pad = String(repeating: "x", count: 1000)
        for i in 0..<700 { SessionMetricsLog.record("stats", ["i": i, "pad": pad]) }
        SessionMetricsLog.flush()
        let size = try FileManager.default.attributesOfItem(atPath: SessionMetricsLog.url.path)[.size] as! Int
        XCTAssertLessThanOrEqual(size, SessionMetricsLog.maxBytes)
        let l = try lines()   // every line still parses
        XCTAssertEqual(l.last?["i"] as? Int, 699, "newest kept")
    }
}
