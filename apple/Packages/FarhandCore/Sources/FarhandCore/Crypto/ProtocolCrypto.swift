import CryptoKit
import Foundation
import SwiftProtobuf

/// Signature / MAC domains (protocol README §1).
public enum Domain {
    public static let peer = "farhand/v1/peer"
    public static let pairRequest = "farhand/v1/pair-request"
    public static let pairChallenge = "farhand/v1/pair-challenge"
    public static let pairResult = "farhand/v1/pair-result"
    public static let pairingSAS = "farhand/v1/pairing-sas"
    public static let pairingWindow = "farhand/v1/pairing-window"
    public static let auth = "farhand/v1/auth"

    /// domain || 0x00 || payload
    public static func separated(_ domain: String, _ payload: Data) -> Data {
        var d = Data(domain.utf8)
        d.append(0)
        d.append(payload)
        return d
    }
}

public enum DeviceID {
    /// Lowercase hex of SHA-256(ed25519_public)[0..16].
    public static func from(ed25519Public: Data) -> String {
        Data(SHA256.hash(data: ed25519Public).prefix(16)).hex
    }

    public static func isValid(_ s: String) -> Bool {
        s.count == 32 && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }
}

public enum Ed25519 {
    public static func verify(publicKey: Data, message: Data, signature: Data) -> Bool {
        guard publicKey.count == 32, signature.count == 64,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: message)
    }
}

// MARK: - Signed peer messages

public enum PeerMessageError: Error, Equatable, CustomStringConvertible {
    case malformed
    case unknownSender
    case badSignature
    case wrongRecipient
    case stale
    case replay

    /// Matches the `error` strings used in protocol/test-vectors/peer-messages.json.
    public var code: String {
        switch self {
        case .malformed: "malformed"
        case .unknownSender: "unknown_sender"
        case .badSignature: "bad_signature"
        case .wrongRecipient: "wrong_recipient"
        case .stale: "stale"
        case .replay: "replay"
        }
    }

    public var description: String { code }
}

public enum PeerMessages {
    public static let maxClockSkewMs: UInt64 = 120_000

    /// Serializes and signs a body. Returns the wire bytes of `SignedPeerMessage`.
    public static func sign(_ body: FHPeerMessageBody, with identity: DeviceIdentity) throws -> Data {
        let bodyBytes: Data = try body.serializedBytes()
        var env = FHSignedPeerMessage()
        env.body = bodyBytes
        env.signature = try identity.sign(Domain.separated(Domain.peer, bodyBytes))
        return try env.serializedBytes()
    }

    /// Builds a body with fresh nonce and timestamp.
    public static func body(from: String, to: String, sessionID: String, nowMs: UInt64 = Clock.nowMs,
                            kind: FHPeerMessageBody.OneOf_Kind) -> FHPeerMessageBody {
        var b = FHPeerMessageBody()
        b.fromDeviceID = from
        b.toDeviceID = to
        b.sessionID = sessionID
        b.timestampMs = nowMs
        b.nonce = Data.random(16)
        b.kind = kind
        return b
    }
}

/// Verifies incoming SignedPeerMessages exactly as protocol README §5 requires.
/// Keeps a replay cache of (sender, nonce) for twice the clock-skew window.
public final class PeerMessageVerifier: @unchecked Sendable {
    private let receiverID: String
    private let lock = NSLock()
    private var seen: [String: UInt64] = [:]

    public init(receiverID: String) {
        self.receiverID = receiverID
    }

    /// - Parameter trustedKey: returns the stored Ed25519 key for a paired device id, or nil.
    public func verify(_ wire: Data, nowMs: UInt64 = Clock.nowMs,
                       trustedKey: (String) -> Data?) -> Result<FHPeerMessageBody, PeerMessageError> {
        guard let env = try? FHSignedPeerMessage(serializedBytes: wire),
              let body = try? FHPeerMessageBody(serializedBytes: env.body) else { return .failure(.malformed) }
        guard let key = trustedKey(body.fromDeviceID) else { return .failure(.unknownSender) }
        guard Ed25519.verify(publicKey: key, message: Domain.separated(Domain.peer, env.body), signature: env.signature) else {
            return .failure(.badSignature)
        }
        guard body.toDeviceID == receiverID else { return .failure(.wrongRecipient) }
        let skew = body.timestampMs > nowMs ? body.timestampMs - nowMs : nowMs - body.timestampMs
        guard skew <= PeerMessages.maxClockSkewMs else { return .failure(.stale) }
        guard body.nonce.count == 16 else { return .failure(.malformed) }
        let cacheKey = "\(body.fromDeviceID):\(body.nonce.hex)"
        lock.lock()
        defer { lock.unlock() }
        if seen[cacheKey] != nil { return .failure(.replay) }
        seen[cacheKey] = nowMs
        if seen.count > 4096 {
            let cutoff = nowMs &- 2 * PeerMessages.maxClockSkewMs
            seen = seen.filter { $0.value >= cutoff }
        }
        return .success(body)
    }
}

public enum Clock {
    public static var nowMs: UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }
}

// MARK: - Pairing

public enum PairingError: Error, Equatable {
    case malformed
    case badMAC
    case badSignature
    case deviceIDMismatch
    case wrongHost
    case unsupportedVersion
}

public enum PairingCrypto {
    public static func mac(inviteSecret: Data, body: Data) -> Data {
        let key = SymmetricKey(data: inviteSecret)
        return Data(HMAC<SHA256>.authenticationCode(for: Domain.separated(Domain.pairRequest, body), using: key))
    }

    public static func makeRequest(_ body: FHPairRequestBody, identity: DeviceIdentity, inviteSecret: Data) throws -> FHPairRequest {
        let bytes: Data = try body.serializedBytes()
        var r = FHPairRequest()
        r.body = bytes
        r.mac = mac(inviteSecret: inviteSecret, body: bytes)
        r.signature = try identity.sign(Domain.separated(Domain.pairRequest, bytes))
        return r
    }

    /// Host side. Verifies MAC (proves the client saw the QR), the device-id/key binding and the client signature.
    public static func verifyRequest(_ req: FHPairRequest, inviteSecret: Data, hostDeviceID: String) throws -> FHPairRequestBody {
        let expected = mac(inviteSecret: inviteSecret, body: req.body)
        guard req.mac.count == 32, constantTimeEqual(expected, req.mac) else { throw PairingError.badMAC }
        guard let body = try? FHPairRequestBody(serializedBytes: req.body) else { throw PairingError.malformed }
        let keys = body.client.keys
        guard keys.ed25519.count == 32, keys.x25519.count == 32, body.clientNonce.count == 16 else { throw PairingError.malformed }
        guard DeviceID.from(ed25519Public: keys.ed25519) == body.client.deviceID else { throw PairingError.deviceIDMismatch }
        guard Ed25519.verify(publicKey: keys.ed25519, message: Domain.separated(Domain.pairRequest, req.body), signature: req.signature) else {
            throw PairingError.badSignature
        }
        guard body.hostDeviceID == hostDeviceID else { throw PairingError.wrongHost }
        return body
    }

    public static func signChallenge(_ body: FHPairChallengeBody, identity: DeviceIdentity) throws -> FHPairChallenge {
        var c = FHPairChallenge()
        c.body = try body.serializedBytes()
        c.signature = try identity.sign(Domain.separated(Domain.pairChallenge, c.body))
        return c
    }

    public static func signResult(_ body: FHPairResultBody, identity: DeviceIdentity) throws -> FHPairResult {
        var r = FHPairResult()
        r.body = try body.serializedBytes()
        r.signature = try identity.sign(Domain.separated(Domain.pairResult, r.body))
        return r
    }

    public static func verifyChallenge(_ c: FHPairChallenge, hostEd25519: Data) throws -> FHPairChallengeBody {
        guard Ed25519.verify(publicKey: hostEd25519, message: Domain.separated(Domain.pairChallenge, c.body), signature: c.signature) else {
            throw PairingError.badSignature
        }
        guard let b = try? FHPairChallengeBody(serializedBytes: c.body), b.hostNonce.count == 16 else { throw PairingError.malformed }
        return b
    }

    public static func verifyResult(_ r: FHPairResult, hostEd25519: Data) throws -> FHPairResultBody {
        guard Ed25519.verify(publicKey: hostEd25519, message: Domain.separated(Domain.pairResult, r.body), signature: r.signature) else {
            throw PairingError.badSignature
        }
        guard let b = try? FHPairResultBody(serializedBytes: r.body) else { throw PairingError.malformed }
        return b
    }

    /// 6-digit SAS (protocol README §4).
    public static func sas(sharedSecret: SharedSecret, inviteSecret: Data, hostEd25519: Data, clientEd25519: Data,
                           hostNonce: Data, clientNonce: Data) -> String {
        let salt = Data(SHA256.hash(data: inviteSecret))
        var info = Domain.separated(Domain.pairingSAS, Data())
        info.append(hostEd25519)
        info.append(clientEd25519)
        info.append(hostNonce)
        info.append(clientNonce)
        let okm = sharedSecret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: info, outputByteCount: 4)
        let n = okm.withUnsafeBytes { raw -> UInt32 in
            raw.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        return String(format: "%06u", n % 1_000_000)
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}
