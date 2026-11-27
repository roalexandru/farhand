import Foundation
import XCTest
@testable import FarhandCore

/// Scripted HTTP responses for APIClient, served in order per path.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply { var status: Int; var headers: [String: String] = [:]; var body: String }
    nonisolated(unsafe) static var replies: [String: [Reply]] = [:]
    nonisolated(unsafe) static var hits: [String: Int] = [:]
    static let lock = NSLock()

    static func reset(_ r: [String: [Reply]]) {
        lock.lock(); replies = r; hits = [:]; lock.unlock()
    }

    static func count(_ path: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return hits[path] ?? 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url!.path
        Self.lock.lock()
        Self.hits[path, default: 0] += 1
        var queue = Self.replies[path] ?? []
        let reply = queue.isEmpty ? Reply(status: 404, body: #"{"error":"not_found"}"#) : queue.removeFirst()
        if queue.isEmpty, let last = Self.replies[path]?.last { queue = [last] } // repeat the final reply
        Self.replies[path] = queue
        Self.lock.unlock()
        let resp = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Clients back off on the Worker's new abuse controls (429, single-use challenges, 4008).
final class APIClientThrottleTests: XCTestCase {
    private let challenge = StubURLProtocol.Reply(status: 200, body: #"{"challenge":"c1","expires_at_ms":0}"#)
    private let token = StubURLProtocol.Reply(status: 200, body: #"{"token":"t","device_id":"d","expires_at_ms":99999999999999}"#)

    private func client() -> APIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        return APIClient(baseURL: URL(string: "https://api.test/api/v1")!, identity: DeviceIdentity.generate(),
                         deviceName: { "Test" }, session: URLSession(configuration: cfg))
    }

    func testShortRetryAfterIsAbsorbedOnce() async throws {
        StubURLProtocol.reset([
            "/api/v1/auth/challenge": [challenge],
            "/api/v1/auth/token": [token],
            "/api/v1/hosts": [.init(status: 429, headers: ["Retry-After": "0"], body: #"{"error":"rate_limited"}"#),
                              .init(status: 200, body: #"{"hosts":[]}"#)],
        ])
        let hosts = try await client().hosts()
        XCTAssertTrue(hosts.isEmpty)
        XCTAssertEqual(StubURLProtocol.count("/api/v1/hosts"), 2)
    }

    func testLongRetryAfterIsReturnedNotLooped() async throws {
        StubURLProtocol.reset([
            "/api/v1/auth/challenge": [challenge],
            "/api/v1/auth/token": [token],
            "/api/v1/hosts": [.init(status: 429, headers: ["Retry-After": "120"], body: #"{"error":"rate_limited"}"#)],
        ])
        do {
            _ = try await client().hosts()
            XCTFail("expected a rate-limit error")
        } catch let e as APIError {
            XCTAssertEqual(e.status, 429)
            XCTAssertEqual(e.code, "rate_limited")
            XCTAssertEqual(e.retryAfter, 120)
        }
        XCTAssertEqual(StubURLProtocol.count("/api/v1/hosts"), 1, "no immediate retry")
    }

    func testUsedChallengeIsReplacedOnce() async throws {
        StubURLProtocol.reset([
            "/api/v1/auth/challenge": [challenge],
            "/api/v1/auth/token": [.init(status: 401, body: #"{"error":"challenge_used"}"#), token],
        ])
        let t = try await client().validToken()
        XCTAssertEqual(t, "t")
        XCTAssertEqual(StubURLProtocol.count("/api/v1/auth/challenge"), 2, "a fresh challenge was fetched")
    }

    func testRetryAfterParsing() {
        XCTAssertEqual(APIClient.retryAfter("7"), 7)
        XCTAssertEqual(APIClient.retryAfter(nil), 1)
        XCTAssertEqual(APIClient.retryAfter("soon"), 1)
        XCTAssertEqual(APIClient.retryAfter("-3"), 1)
        XCTAssertEqual(APIClient.retryAfter("99999999"), 3600)
    }

    func testThrottledReconnectWaitsLonger() {
        XCTAssertEqual(SignalingClient.reconnectDelay(attempt: 1), 0.25)
        XCTAssertEqual(SignalingClient.reconnectDelay(attempt: 20), 10)
        XCTAssertEqual(SignalingClient.reconnectDelay(attempt: 1, minDelay: SignalingClient.throttledDelay), SignalingClient.throttledDelay)
        XCTAssertEqual(SignalingClient.floodCloseCode, 4008)
    }
}
