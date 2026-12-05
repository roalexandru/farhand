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

/// A session id: 16 random bytes chosen by the client for each connection attempt, as 32
/// lowercase hex digits (protocol README §5). Never empty: no message is "for any session".
public enum SessionID {
    public static func isValid(_ s: String) -> Bool { DeviceID.isValid(s) }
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
    /// The sender has more unexpired messages on record than the replay cache keeps for
    /// one device; a new one can't be told from a replay, so it is refused.
    case rateLimited

    /// Matches the `error` strings used in protocol/test-vectors/peer-messages.json.
    public var code: String {
        switch self {
        case .malformed: "malformed"
        case .unknownSender: "unknown_sender"
        case .badSignature: "bad_signature"
        case .wrongRecipient: "wrong_recipient"
        case .stale: "stale"
        case .replay: "replay"
        case .rateLimited: "rate_limited"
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
///
/// The cache is bounded per sender (security review F-19): an entry leaves when it is
/// older than the window, and a sender whose share is full is refused (`rateLimited`)
/// rather than letting older nonces be forgotten, which would let them be replayed.
public final class PeerMessageVerifier: @unchecked Sendable {
    /// Nonces remembered per sender (the Worker lets a socket send 20 frames a second,
    /// so an honest peer stays far below this in the 240 s an entry lives).
    public static let maxNoncesPerSender = 1024
    /// Senders remembered at once. Only verified, paired senders get an entry.
    static let maxSenders = 256
    static let retentionMs = 2 * PeerMessages.maxClockSkewMs

    private struct Seen {
        var nonces: Set<Data> = []
        /// Oldest first, from `head`.
        var order: [(nonce: Data, at: UInt64)] = []
        var head = 0

        var isEmpty: Bool { nonces.isEmpty }

        mutating func prune(before cutoff: UInt64) {
            while head < order.count, order[head].at < cutoff {
                nonces.remove(order[head].nonce)
                head += 1
            }
            if head > 256 { order.removeFirst(head); head = 0 }
        }

        mutating func insert(_ nonce: Data, at: UInt64) {
            nonces.insert(nonce)
            order.append((nonce, at))
        }
    }

    private let receiverID: String
    private let notBeforeMs: UInt64?
    private let lock = NSLock()
    private var seen: [String: Seen] = [:]

    /// - Parameter notBeforeMs: when this verifier's replay cache began (a host passes its
    ///   start time). The cache is only in memory, so a message signed before that could
    ///   have been accepted by the previous process and is refused as `stale`: an offer
    ///   captured before a restart can't be replayed after it. A message a peer creates
    ///   after the restart passes (by its own clock: a client whose clock runs behind the
    ///   host's is refused for that long after the host starts, then retries).
    public init(receiverID: String, notBeforeMs: UInt64? = nil) {
        self.receiverID = receiverID
        self.notBeforeMs = notBeforeMs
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
        if let notBeforeMs, body.timestampMs < notBeforeMs { return .failure(.stale) }
        guard body.nonce.count == 16 else { return .failure(.malformed) }
        lock.lock()
        defer { lock.unlock() }
        let cutoff = nowMs > Self.retentionMs ? nowMs - Self.retentionMs : 0
        var mine = seen[body.fromDeviceID] ?? Seen()
        mine.prune(before: cutoff)
        defer { seen[body.fromDeviceID] = mine.isEmpty ? nil : mine }
        if mine.nonces.contains(body.nonce) { return .failure(.replay) }
        guard mine.nonces.count < Self.maxNoncesPerSender else { return .failure(.rateLimited) }
        if mine.isEmpty, seen[body.fromDeviceID] == nil, seen.count >= Self.maxSenders {
            // Room for a new sender only once others' entries have expired.
            for id in Array(seen.keys) {
                seen[id]?.prune(before: cutoff)
                if seen[id]?.isEmpty == true { seen[id] = nil }
            }
            guard seen.count < Self.maxSenders else { return .failure(.rateLimited) }
        }
        mine.insert(body.nonce, at: nowMs)
        return .success(body)
    }

    /// Entries held right now (tests).
    var cachedNonceCount: Int { lock.withLock { seen.values.reduce(0) { $0 + $1.nonces.count } } }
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

    /// What binds a PairChallenge and a PairResult to one request (F-17): SHA-256 of the
    /// signed PairRequest body, which holds the client's keys, nonce and timestamp.
    public static func requestHash(_ requestBody: Data) -> Data {
        Data(SHA256.hash(data: requestBody))
    }

    /// How a host-signed challenge or result relates to the ceremony this client started.
    public enum Ceremony: Equatable, Sendable {
        /// It names this ceremony.
        case bound
        /// It names none, and the host's invite didn't promise to (a host before 0.1.11).
        case unbound
        /// It names another ceremony (a replay), or names none although the invite said
        /// this host binds (the binding was stripped): ignore it.
        case foreign
    }

    /// - Parameters:
    ///   - requestHash, hostNonce: from the signed body (`hostNonce` nil for a challenge,
    ///     whose own nonce is what it introduces).
    ///   - expectedHostNonce: the nonce of the challenge this client accepted.
    ///   - hostBinds: the invite said so (`b=1`): read from the QR, so no server can strip it.
    public static func ceremony(requestHash: Data, hostNonce: Data? = nil, expectedRequestHash: Data,
                                expectedHostNonce: Data? = nil, hostBinds: Bool) -> Ceremony {
        if requestHash.isEmpty && (hostNonce ?? Data()).isEmpty { return hostBinds ? .foreign : .unbound }
        guard constantTimeEqual(requestHash, expectedRequestHash) else { return .foreign }
        if let hostNonce {
            guard let expectedHostNonce, constantTimeEqual(hostNonce, expectedHostNonce) else { return .foreign }
        }
        return .bound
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
