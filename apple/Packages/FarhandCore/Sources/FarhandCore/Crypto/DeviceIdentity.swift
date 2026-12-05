import CryptoKit
import Foundation

public enum KeyAgreementError: Error, Equatable {
    /// The peer's X25519 key is a small-order point: the shared secret would be all zeros.
    case weakPeerKey
}

/// A device's long-term keys: Ed25519 for signing, X25519 for pairing key agreement.
public final class DeviceIdentity: @unchecked Sendable {
    public let signingKey: Curve25519.Signing.PrivateKey
    public let agreementKey: Curve25519.KeyAgreement.PrivateKey
    public let deviceID: String

    public init(signingKey: Curve25519.Signing.PrivateKey, agreementKey: Curve25519.KeyAgreement.PrivateKey) {
        self.signingKey = signingKey
        self.agreementKey = agreementKey
        self.deviceID = DeviceID.from(ed25519Public: signingKey.publicKey.rawRepresentation)
    }

    /// Deterministic keys from raw seeds (used by test vectors).
    public convenience init(ed25519Seed: Data, x25519Private: Data) throws {
        try self.init(signingKey: .init(rawRepresentation: ed25519Seed), agreementKey: .init(rawRepresentation: x25519Private))
    }

    public static func generate() -> DeviceIdentity {
        DeviceIdentity(signingKey: .init(), agreementKey: .init())
    }

    public var ed25519Public: Data { signingKey.publicKey.rawRepresentation }
    public var x25519Public: Data { agreementKey.publicKey.rawRepresentation }

    public var keys: FHDeviceKeys {
        var k = FHDeviceKeys()
        k.ed25519 = ed25519Public
        k.x25519 = x25519Public
        return k
    }

    public func sign(_ message: Data) throws -> Data {
        try signingKey.signature(for: message)
    }

    /// X25519 with the peer's key. A small-order peer key (the all-zero point and its
    /// kin) makes the result all zeros whatever our key is, so anyone could compute the
    /// pairing code from it: refused (RFC 7748 §6.1; security review F-41). CryptoKit
    /// may refuse such keys itself; this check doesn't depend on that.
    public func sharedSecret(with peerX25519: Data) throws -> SharedSecret {
        let secret = try agreementKey.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peerX25519))
        // OR over every byte: no early exit.
        guard secret.withUnsafeBytes({ $0.reduce(UInt8(0)) { $0 | $1 } }) != 0 else { throw KeyAgreementError.weakPeerKey }
        return secret
    }

    /// Loads the identity from the key store, creating and saving a new one only when
    /// the store says definitively that no key exists. Store errors and a malformed
    /// blob throw instead of silently replacing the identity (security review F-30).
    public static func loadOrCreate(store: KeyStore = DefaultKeyStore.make()) throws -> DeviceIdentity {
        try loadOrCreateReporting(store: store).identity
    }

    /// `loadOrCreate`, also saying whether a new identity was generated (so the app can
    /// explain why existing pairings stopped working, e.g. after the F-02 upgrade).
    public static func loadOrCreateReporting(store: KeyStore = DefaultKeyStore.make()) throws -> (identity: DeviceIdentity, created: Bool) {
        if let data = try store.load() {
            guard data.count == 64 else { throw DeviceIdentityError.malformedKey(byteCount: data.count) }
            return (try DeviceIdentity(ed25519Seed: data.prefix(32), x25519Private: data.suffix(32)), false)
        }
        let id = generate()
        var blob = id.signingKey.rawRepresentation
        blob.append(id.agreementKey.rawRepresentation)
        try store.save(blob)
        return (id, true)
    }
}

public enum DeviceIdentityError: Error, Equatable {
    /// The stored key blob isn't the expected 64 bytes; refuse rather than overwrite it.
    case malformedKey(byteCount: Int)
}
