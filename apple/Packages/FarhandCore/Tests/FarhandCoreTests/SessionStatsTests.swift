import XCTest
@testable import FarhandCore

final class SessionStatsTests: XCTestCase {
    /// Idle screens deliver ~5 fps; the estimate must not add a 200 ms frame wait.
    func testIdleScreenDoesNotInflateLatency() {
        var s = SessionStats()
        s.rttMs = 6; s.jitterBufferMs = 20; s.avgDecodeMs = 2
        s.fps = 5
        XCTAssertEqual(s.estimatedLatencyMs!, 3 + 20 + 2 + 1000.0 / 30, accuracy: 0.01)
        s.fps = 60
        XCTAssertEqual(s.estimatedLatencyMs!, 3 + 20 + 2 + 1000.0 / 60, accuracy: 0.01)
        s.rttMs = nil
        XCTAssertNil(s.estimatedLatencyMs)
    }
}
