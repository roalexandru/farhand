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

    /// Lifetime counters as WebRTC reports them on the receiving side.
    private func inbound(frames: Int64, decodeS: Double, jbDelayS: Double, jbEmitted: Double) -> SessionStats {
        var s = SessionStats()
        s.framesDecoded = frames; s.totalDecodeTimeS = decodeS
        s.jitterBufferDelayS = jbDelayS; s.jitterBufferEmitted = jbEmitted
        if frames > 0 { s.avgDecodeMs = decodeS * 1000 / Double(frames) }
        if jbEmitted > 0 { s.jitterBufferMs = jbDelayS * 1000 / jbEmitted }
        return s
    }

    /// The bug: one bad second (600 ms jitter buffer over 60 frames) kept the lifetime
    /// average high long after the network recovered. The sampler reports the last interval.
    func testJitterRecoversAfterSpike() {
        var sampler = StatsSampler()
        let t0 = Date()
        // 10 s of 20 ms buffering at 60 fps.
        var s = inbound(frames: 600, decodeS: 1.2, jbDelayS: 12, jbEmitted: 600)
        sampler.apply(to: &s, now: t0)
        XCTAssertEqual(s.jitterBufferMs!, 20, accuracy: 0.01)          // first sample: lifetime
        // A 1 s spike: 60 frames at 600 ms each.
        s = inbound(frames: 660, decodeS: 1.32, jbDelayS: 12 + 36, jbEmitted: 660)
        sampler.apply(to: &s, now: t0.addingTimeInterval(1))
        XCTAssertEqual(s.jitterBufferMs!, 600, accuracy: 0.01)
        XCTAssertEqual(s.fps!, 60, accuracy: 0.01)
        // Back to 20 ms: the next interval says 20, while the lifetime average is still ~72.
        s = inbound(frames: 720, decodeS: 1.44, jbDelayS: 48 + 1.2, jbEmitted: 720)
        XCTAssertEqual(s.jitterBufferMs!, 68.33, accuracy: 0.01)
        sampler.apply(to: &s, now: t0.addingTimeInterval(2))
        XCTAssertEqual(s.jitterBufferMs!, 20, accuracy: 0.01)
        XCTAssertEqual(s.avgDecodeMs!, 2, accuracy: 0.01)
    }

    /// No new frames (idle screen): keep the last interval's numbers, report 0 fps.
    func testIdleIntervalKeepsLastFigures() {
        var sampler = StatsSampler()
        let t0 = Date()
        var s = inbound(frames: 100, decodeS: 0.2, jbDelayS: 2, jbEmitted: 100)
        sampler.apply(to: &s, now: t0)
        s = inbound(frames: 160, decodeS: 0.38, jbDelayS: 3.8, jbEmitted: 160)
        sampler.apply(to: &s, now: t0.addingTimeInterval(1))
        XCTAssertEqual(s.jitterBufferMs!, 30, accuracy: 0.01)
        XCTAssertEqual(s.avgDecodeMs!, 3, accuracy: 0.01)
        s = inbound(frames: 160, decodeS: 0.38, jbDelayS: 3.8, jbEmitted: 160)
        sampler.apply(to: &s, now: t0.addingTimeInterval(2))
        XCTAssertEqual(s.fps!, 0, accuracy: 0.01)
        XCTAssertEqual(s.jitterBufferMs!, 30, accuracy: 0.01)
        XCTAssertEqual(s.avgDecodeMs!, 3, accuracy: 0.01)
    }

    /// Two polls 100 ms apart reuse the last interval instead of a noisy short window.
    func testCloseSamplesReuseLastInterval() {
        var sampler = StatsSampler()
        let t0 = Date()
        var s = inbound(frames: 0, decodeS: 0, jbDelayS: 0, jbEmitted: 0)
        sampler.apply(to: &s, now: t0)
        s = inbound(frames: 60, decodeS: 0.12, jbDelayS: 1.2, jbEmitted: 60)
        sampler.apply(to: &s, now: t0.addingTimeInterval(1))
        XCTAssertEqual(s.fps!, 60, accuracy: 0.01)
        s = inbound(frames: 70, decodeS: 0.5, jbDelayS: 9, jbEmitted: 70)
        sampler.apply(to: &s, now: t0.addingTimeInterval(1.1))
        XCTAssertEqual(s.fps!, 60, accuracy: 0.01)
        XCTAssertEqual(s.jitterBufferMs!, 20, accuracy: 0.01)
        // The next full interval is measured from the last accepted sample (t0+1).
        s = inbound(frames: 120, decodeS: 0.24, jbDelayS: 2.4, jbEmitted: 120)
        sampler.apply(to: &s, now: t0.addingTimeInterval(2))
        XCTAssertEqual(s.fps!, 60, accuracy: 0.01)
        XCTAssertEqual(s.jitterBufferMs!, 20, accuracy: 0.01)
    }

    /// A new stream resets the counters; fall back to its lifetime averages, never negative.
    func testCounterResetStartsOver() {
        var sampler = StatsSampler()
        let t0 = Date()
        var s = inbound(frames: 600, decodeS: 1.2, jbDelayS: 12, jbEmitted: 600)
        sampler.apply(to: &s, now: t0)
        s = inbound(frames: 30, decodeS: 0.15, jbDelayS: 1.5, jbEmitted: 30)
        sampler.apply(to: &s, now: t0.addingTimeInterval(1))
        XCTAssertEqual(s.jitterBufferMs!, 50, accuracy: 0.01)
        XCTAssertEqual(s.avgDecodeMs!, 5, accuracy: 0.01)
        s = inbound(frames: 90, decodeS: 0.27, jbDelayS: 2.7, jbEmitted: 90)
        sampler.apply(to: &s, now: t0.addingTimeInterval(2))
        XCTAssertEqual(s.fps!, 60, accuracy: 0.01)
        XCTAssertEqual(s.jitterBufferMs!, 20, accuracy: 0.01)
    }

    /// Sending side: fps and encode time come from framesEncoded / totalEncodeTime deltas.
    func testEncoderSideUsesEncodedFrames() {
        var sampler = StatsSampler()
        let t0 = Date()
        var s = SessionStats(); s.framesEncoded = 300; s.totalEncodeTimeS = 3; s.avgEncodeMs = 10
        sampler.apply(to: &s, now: t0)
        s = SessionStats(); s.framesEncoded = 360; s.totalEncodeTimeS = 3.24; s.avgEncodeMs = 9
        sampler.apply(to: &s, now: t0.addingTimeInterval(1))
        XCTAssertEqual(s.fps!, 60, accuracy: 0.01)
        XCTAssertEqual(s.avgEncodeMs!, 4, accuracy: 0.01)
    }
}

/// After a Wi-Fi <-> 5G switch WebRTC can move paths without leaving "connected";
/// the client must leave "Reconnecting…" once frames flow again.
final class MediaRecoveryRuleTests: XCTestCase {
    /// The 5.8 s Wi-Fi → cellular recovery: a retry 4 s in threw away an answered
    /// restart whose ICE was still checking the new path.
    func testAnsweredRestartIsGivenTimeBeforeRetry() {
        XCTAssertFalse(ClientSession.shouldRetryRestart(answeredAgo: 2, linkFailed: false))
        XCTAssertFalse(ClientSession.shouldRetryRestart(answeredAgo: 7.9, linkFailed: false))
    }

    func testUnansweredFailedOrStaleRestartRetries() {
        XCTAssertTrue(ClientSession.shouldRetryRestart(answeredAgo: nil, linkFailed: false), "offer or answer lost")
        XCTAssertTrue(ClientSession.shouldRetryRestart(answeredAgo: 2, linkFailed: true), "ICE failed")
        XCTAssertTrue(ClientSession.shouldRetryRestart(answeredAgo: 8, linkFailed: false), "answered but stuck")
    }

    func testFramesOnConnectedLinkMeanRecovered() {
        XCTAssertTrue(ClientSession.mediaRecovered(previousFrames: 100, frames: 120, linkConnected: true))
    }
    func testNoNewFramesIsNotRecovered() {
        XCTAssertFalse(ClientSession.mediaRecovered(previousFrames: 120, frames: 120, linkConnected: true))
    }
    func testFramesWithoutConnectedLinkIsNotRecovered() {
        XCTAssertFalse(ClientSession.mediaRecovered(previousFrames: 100, frames: 130, linkConnected: false))
    }
    func testFirstSampleHasNoBaseline() {
        XCTAssertFalse(ClientSession.mediaRecovered(previousFrames: nil, frames: 130, linkConnected: true))
    }
}
