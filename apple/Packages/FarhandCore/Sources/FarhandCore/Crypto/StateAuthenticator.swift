import CryptoKit
import Foundation

/// HMAC-SHA256 over local state files, with the 32-byte key held in a `KeyStore`
/// (the keychain in production). Security review F-01: same-user malware can write
/// `~/Library/Application Support/Farhand`, but can't read Farhand's keychain item,
/// so it can't produce a state file Farhand will accept.
///
/// One instance per key: `keychain` is shared process-wide so concurrent stores
/// never race to create two different keys.
public final class StateAuthenticator: @unchecked Sendable {
    private let secrets: KeyStore
    private let counters: StateCounterStore
    private let lock = NSLock()
    private var cached: SymmetricKey?

    /// `counters` holds each state file's write generation (rollback protection, see
    /// `TrustStore`). The default keeps them in memory, for tests and previews.
    public init(secrets: KeyStore, counters: StateCounterStore = InMemoryStateCounters()) {
        self.secrets = secrets
        self.counters = counters
    }

    /// The production authenticator (keychain item `ai.pmnotes.farhand.state`, plus one
    /// small counter item per state file).
    public static let keychain = StateAuthenticator(
        secrets: DefaultKeyStore.make(service: "ai.pmnotes.farhand.state", account: "state-mac-v1", fileName: "state-mac-v1.bin"),
        counters: KeychainStateCounters())

    /// The highest generation this device has written for the file at `url`, or nil if
    /// none was ever recorded. Errors throw (never read as "none").
    func generation(for url: URL) throws -> UInt64? {
        guard let data = try counters.store(for: url).load() else { return nil }
        guard data.count == 8 else { throw StateAuthenticatorError.malformedCounter }
        return data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    func setGeneration(_ value: UInt64, for url: URL) throws {
        let bytes = (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
        try counters.store(for: url).save(Data(bytes))
    }

    /// Removes the counter for `url`, only to undo creating one for a file that was then
    /// never written (`TrustStore.persistLocked`).
    func forgetGeneration(for url: URL) {
        try? counters.store(for: url).delete()
    }

    /// A key that lives only in this process: files it signs don't verify after a
    /// restart (they fail closed). For tests and previews.
    public static let processLocal = StateAuthenticator(secrets: InMemoryKeyStore())

    /// The key if it exists. nil means the store said "not found"; errors throw.
    func existingKey() throws -> SymmetricKey? {
        lock.lock(); defer { lock.unlock() }
        return try loadLocked()
    }

    /// The key, creating it on first use.
    func key() throws -> SymmetricKey {
        lock.lock(); defer { lock.unlock() }
        if let k = try loadLocked() { return k }
        let k = SymmetricKey(size: .bits256)
        try secrets.save(k.withUnsafeBytes { Data($0) })
        cached = k
        return k
    }

    private func loadLocked() throws -> SymmetricKey? {
        if let cached { return cached }
        guard let data = try secrets.load() else { return nil }
        guard data.count == 32 else { throw StateAuthenticatorError.malformedKey }
        cached = SymmetricKey(data: data)
        return cached
    }

    /// The MAC is bound to `label` so one valid file can't be swapped in for another
    /// (e.g. `trusted-hosts.json` copied over `trusted-clients.json`).
    static func mac(_ payload: Data, label: String, key: SymmetricKey) -> Data {
        var input = Data("farhand-state-v1\u{0}\(label)\u{0}".utf8)
        input.append(payload)
        return Data(HMAC<SHA256>.authenticationCode(for: input, using: key))
    }

    static func verify(_ payload: Data, label: String, mac: Data, key: SymmetricKey) -> Bool {
        var input = Data("farhand-state-v1\u{0}\(label)\u{0}".utf8)
        input.append(payload)
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: input, using: key)
    }
}

public enum StateAuthenticatorError: Error, Equatable {
    case malformedKey
    case malformedCounter
}

/// Where the per-file write generations live (security review F-01, rollback).
public protocol StateCounterStore: Sendable {
    func store(for url: URL) -> KeyStore
}

/// Keychain items `ai.pmnotes.farhand.state` / `counter-<file name>`. Same protection as
/// the MAC key: same-user malware can replay an old file, but can't lower the counter.
public struct KeychainStateCounters: StateCounterStore {
    public init() {}
    public func store(for url: URL) -> KeyStore {
        DefaultKeyStore.make(service: "ai.pmnotes.farhand.state", account: "counter-\(url.lastPathComponent)",
                             fileName: "state-counter-\(url.lastPathComponent).bin")
    }
}

/// Counters in memory, keyed by full path. Share one instance between authenticators
/// to simulate a relaunch in tests.
public final class InMemoryStateCounters: StateCounterStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stores: [String: InMemoryKeyStore] = [:]

    public init() {}

    public func store(for url: URL) -> KeyStore {
        lock.lock(); defer { lock.unlock() }
        if let s = stores[url.path] { return s }
        let s = InMemoryKeyStore()
        stores[url.path] = s
        return s
    }
}
