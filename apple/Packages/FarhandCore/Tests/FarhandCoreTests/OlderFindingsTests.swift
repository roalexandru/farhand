import CryptoKit
import Foundation
import XCTest
@testable import FarhandCore

/// Leftovers of the first security review closed later: revoke retry (F-22), the Apple
/// sign-in nonce and unlink (F-25, F-37) and small-order X25519 keys (F-41).
final class OlderFindingsTests: XCTestCase {
    private let challenge = StubURLProtocol.Reply(status: 200, body: #"{"challenge":"c1.abc","expires_at_ms":0}"#)
    private let token = StubURLProtocol.Reply(status: 200, body: #"{"token":"t","device_id":"d","expires_at_ms":99999999999999}"#)
    private let ok = StubURLProtocol.Reply(status: 200, body: #"{"ok":true,"revoked":true}"#)
    private let down = StubURLProtocol.Reply(status: 503, body: #"{"error":"unavailable"}"#)

    private func client(_ identity: DeviceIdentity = DeviceIdentity.generate()) -> APIClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        return APIClient(baseURL: URL(string: "https://api.test/api/v1")!, identity: identity,
                         deviceName: { "Test" }, session: URLSession(configuration: cfg))
    }

    private func trustStore() -> (TrustStore, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trust-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return (TrustStore(url: url), url)
    }

    private func peer(_ name: String = "Phone") -> TrustedPeer {
        let c = DeviceIdentity.generate()
        return TrustedPeer(deviceID: c.deviceID, ed25519: c.ed25519Public, x25519: c.x25519Public, name: name, platform: 2)
    }

    private func host(_ trust: TrustStore, api: APIClient?) -> HostService {
        let id = DeviceIdentity.generate()
        return HostService(identity: id, trust: trust, transport: InMemoryRoom(hostID: id.deviceID).endpoint(deviceID: id.deviceID), api: api,
                           hostName: "Mac", iceProvider: { IceConfig(servers: [], forceRelay: false) })
    }

    // MARK: F-22

    func testAFailedServerRevokeIsRememberedAndRetriedUntilItSucceeds() async throws {
        let (trust, url) = trustStore()
        let phone = peer()
        XCTAssertTrue(trust.add(phone))
        let path = "/api/v1/pairings/\(phone.deviceID)"
        StubURLProtocol.reset(["/api/v1/auth/challenge": [challenge], "/api/v1/auth/token": [token], path: [down, down, ok]])
        let service = host(trust, api: client())

        do {
            try await service.revoke(phone.deviceID)
            XCTFail("the server error is still reported")
        } catch let e as APIError {
            XCTAssertEqual(e.status, 503)
        }
        XCTAssertNil(trust.peer(phone.deviceID), "trust is removed at once, whatever the server says")
        XCTAssertEqual(service.pendingRevokes, [phone.deviceID])
        // Kept in the signed file: a relaunch still knows.
        XCTAssertEqual(TrustStore(url: url).flagNames(withPrefix: HostService.pendingRevokePrefix), ["revoke.pending.\(phone.deviceID)"])

        let stillPending = await service.retryPendingRevokes()
        XCTAssertEqual(stillPending, 1, "still unreachable: kept")
        let left = await service.retryPendingRevokes()
        XCTAssertEqual(left, 0)
        XCTAssertEqual(StubURLProtocol.count(path), 3)
        XCTAssertTrue(TrustStore(url: url).flagNames(withPrefix: HostService.pendingRevokePrefix).isEmpty)
        _ = await service.retryPendingRevokes()
        XCTAssertEqual(StubURLProtocol.count(path), 3, "nothing left to retry")
    }

    func testARevokeTheServerConfirmsLeavesNothingPending() async throws {
        let (trust, _) = trustStore()
        let phone = peer()
        XCTAssertTrue(trust.add(phone))
        StubURLProtocol.reset(["/api/v1/auth/challenge": [challenge], "/api/v1/auth/token": [token],
                               "/api/v1/pairings/\(phone.deviceID)": [ok]])
        let service = host(trust, api: client())
        try await service.revoke(phone.deviceID)
        XCTAssertTrue(service.pendingRevokes.isEmpty)
        XCTAssertNil(trust.peer(phone.deviceID))
    }

    func testADevicePairedAgainIsNotRevokedByALateRetry() async throws {
        let (trust, _) = trustStore()
        let phone = peer()
        XCTAssertTrue(trust.add(phone))
        let path = "/api/v1/pairings/\(phone.deviceID)"
        StubURLProtocol.reset(["/api/v1/auth/challenge": [challenge], "/api/v1/auth/token": [token], path: [down, ok]])
        let service = host(trust, api: client())
        _ = try? await service.revoke(phone.deviceID)
        XCTAssertEqual(service.pendingRevokes, [phone.deviceID])
        XCTAssertTrue(trust.add(phone))   // paired again before the server was reachable
        let left = await service.retryPendingRevokes()
        XCTAssertEqual(left, 0)
        XCTAssertEqual(StubURLProtocol.count(path), 1, "no second DELETE: the new pairing stays")
        XCTAssertNotNil(trust.peer(phone.deviceID))
    }

    func testPendingRevokesAreRetriedWhenSignalingConnects() async throws {
        let (trust, _) = trustStore()
        let phone = peer()
        XCTAssertTrue(trust.setFlag(HostService.pendingRevokePrefix + phone.deviceID, true))   // left by an earlier run
        XCTAssertTrue(trust.setFlag(HostService.pendingRevokePrefix + "../../hosts", true))    // not a device ID: dropped, never sent
        let path = "/api/v1/pairings/\(phone.deviceID)"
        StubURLProtocol.reset(["/api/v1/auth/challenge": [challenge], "/api/v1/auth/token": [token], path: [ok]])
        let id = DeviceIdentity.generate()
        let transport = InMemoryRoom(hostID: id.deviceID).endpoint(deviceID: id.deviceID)
        let service = HostService(identity: id, trust: trust, transport: transport, api: client(id),
                                  hostName: "Mac", iceProvider: { IceConfig(servers: [], forceRelay: false) })
        service.start()
        defer { service.stop() }
        let deadline = Date().addingTimeInterval(5)
        while !service.pendingRevokes.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(service.pendingRevokes.isEmpty)
        XCTAssertEqual(StubURLProtocol.count(path), 1)
    }

    // MARK: F-25 / F-37

    func testAppleNonceMatchesTheWorkersConstruction() {
        // hex SHA-256("farhand/v1/apple-nonce" || 0x00 || "c1.abc|0123456789abcdef0123456789abcdef"), computed independently.
        XCTAssertEqual(AppleSignIn.nonce(challenge: "c1.abc", deviceID: "0123456789abcdef0123456789abcdef"),
                       "8dffb62d880c587ecba7b8caccbcb925ce074f74697de13965908f906dde6b10")
        XCTAssertNotEqual(AppleSignIn.nonce(challenge: "c1.abc", deviceID: "0123456789abcdef0123456789abcdee"),
                          AppleSignIn.nonce(challenge: "c1.abc", deviceID: "0123456789abcdef0123456789abcdef"))
    }

    func testAppleLinkFetchesAChallengeBindsItToThisDeviceAndUnlinks() async throws {
        let id = DeviceIdentity.generate()
        StubURLProtocol.reset([
            "/api/v1/auth/challenge": [challenge], "/api/v1/auth/token": [token],
            "/api/v1/auth/apple": [.init(status: 200, body: #"{"user_id":"u1"}"#), .init(status: 200, body: #"{"ok":true,"unlinked":true}"#),
                                   .init(status: 200, body: #"{"ok":true,"unlinked":false}"#)],
        ])
        let api = client(id)
        let link = try await api.appleLinkChallenge()
        XCTAssertEqual(link.challenge, "c1.abc")
        XCTAssertEqual(link.nonce, AppleSignIn.nonce(challenge: "c1.abc", deviceID: id.deviceID))
        XCTAssertEqual(link.nonce.count, 64)
        let user = try await api.linkApple(identityToken: "header.payload.signature", challenge: link.challenge)
        XCTAssertEqual(user, "u1")
        let unlinked = try await api.unlinkApple()
        XCTAssertTrue(unlinked)
        let again = try await api.unlinkApple()
        XCTAssertFalse(again, "nothing was linked any more")
    }

    // MARK: F-41

    /// The small-order points of Curve25519 (RFC 7748 §6.1, as listed for X25519
    /// implementations): the agreement with any of them is all zeros.
    func testSmallOrderPeerKeysAreRefused() throws {
        let points = [
            "0000000000000000000000000000000000000000000000000000000000000000",
            "0100000000000000000000000000000000000000000000000000000000000000",
            "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
            "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
            "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
            "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
            "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
        ]
        let identity = DeviceIdentity.generate()
        for hex in points {
            let key = try XCTUnwrap(Data(hex: hex))
            XCTAssertThrowsError(try identity.sharedSecret(with: key), hex)
        }
        // An honest key still agrees, and both sides get the same secret.
        let other = DeviceIdentity.generate()
        let a = try identity.sharedSecret(with: other.x25519Public)
        let b = try other.sharedSecret(with: identity.x25519Public)
        XCTAssertEqual(a.withUnsafeBytes { Data($0) }, b.withUnsafeBytes { Data($0) })
    }

    /// What CryptoKit does on its own with a small-order key, for the record: the
    /// explicit check in `DeviceIdentity.sharedSecret` must hold either way.
    func testCryptoKitAloneOnTheAllZeroPoint() {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let zero = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(count: 32))
        let secret = zero.flatMap { try? key.sharedSecretFromKeyAgreement(with: $0) }
        let allZero = secret.map { $0.withUnsafeBytes { $0.allSatisfy { $0 == 0 } } }
        print("F-41 probe: CryptoKit accepts the all-zero public key: \(zero != nil); agreement: \(secret == nil ? "throws" : allZero == true ? "returns all zeros" : "returns a non-zero secret")")
        XCTAssertNotEqual(allZero, false, "a small-order point can't give a non-zero secret")
    }
}
