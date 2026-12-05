import CryptoKit
import Foundation

/// A device this device has paired with (public keys only).
public struct TrustedPeer: Codable, Equatable, Identifiable, Sendable {
    public var id: String { deviceID }
    public var deviceID: String
    public var ed25519: Data
    public var x25519: Data
    public var name: String
    public var platform: Int
    public var pairedAt: Date
    public var apiBase: String

    public init(deviceID: String, ed25519: Data, x25519: Data, name: String, platform: Int, pairedAt: Date = Date(), apiBase: String = "") {
        self.deviceID = deviceID
        self.ed25519 = ed25519
        self.x25519 = x25519
        self.name = name
        self.platform = platform
        self.pairedAt = pairedAt
        self.apiBase = apiBase
    }

    /// Well-formed keys, and the id is the hash of the signing key.
    var isWellFormed: Bool {
        ed25519.count == 32 && x25519.count == 32 && DeviceID.from(ed25519Public: ed25519) == deviceID
    }
}

/// Why the store's file wasn't loaded. The store then starts empty (fails closed):
/// nobody is trusted until the user pairs again.
public enum TrustStoreProblem: Equatable, Sendable {
    /// The MAC key couldn't be read (e.g. keychain locked or broken). The file is left
    /// untouched and writes are refused until `reload()` succeeds.
    case keyUnavailable(String)
    /// The file failed verification and was moved aside to `<name>.rejected`.
    case rejected(Reason)

    public enum Reason: String, Sendable {
        case badMAC, missingKey, malformed, invalidEntries, legacyFormat, unreadable
        /// An older file than the last one this device wrote (replayed backup).
        case rollback
        /// The record of the last file written (the rollback counter) is gone although
        /// the key that signed this file is still there: it was removed outside Farhand,
        /// so nothing shows this file is the latest one.
        case missingCounter
        /// The file is gone although this device has written one before.
        case missingFile
    }

    public var message: String {
        switch self {
        case .keyUnavailable:
            "Farhand couldn't unlock its list of paired devices, so no device can connect. Try again after unlocking your keychain."
        case .rejected(.missingFile):
            "Farhand's list of paired devices was deleted outside Farhand. No device can connect until you pair again."
        case .rejected(.missingCounter):
            "Farhand's record of its latest list of paired devices was removed outside Farhand, so the list couldn't be checked and was discarded. No device can connect until you pair again."
        case .rejected(.rollback):
            "Farhand's list of paired devices was replaced with an older copy outside Farhand and was discarded. No device can connect until you pair again."
        case .rejected:
            "Farhand's list of paired devices was changed outside Farhand and was discarded. No device can connect until you pair again."
        }
    }
}

/// The authoritative local list of paired peers. Signed peer messages are only
/// accepted from devices in this list, independent of what the server says.
///
/// Security review F-01: the file is authenticated with an HMAC whose key lives in
/// the keychain, entries are re-validated on load, and any failure fails closed
/// (empty store) and visibly (`problem`). The same envelope carries a few boolean
/// `flags` (the host's pause state) so they get the same protection; deleting the
/// file to clear a flag also drops every trusted device.
///
/// Rollback: every write carries a generation number, and the highest one written is
/// kept in the keychain next to the MAC key. A replayed older file (one that would
/// bring back a revoked device or clear a pause) is rejected, and so is a missing file
/// once one was written. The counter is its own keychain item, so it can be deleted
/// without the key: a signed file with no counter is therefore rejected too
/// (`missingCounter`), never taken as the first one, and a counter that is created anew
/// starts above every earlier file (at the current time), so deleting it can only lose
/// the list, never bring an old one back. To keep the rejection from hitting an honest
/// install, the counter is created before the first file is written (a write that can't
/// record it fails), and every released build has written one with each file since
/// before 0.1.0.
///
/// Changes that can't be saved (keychain locked, disk error) still apply in memory and
/// are remembered: removals and flags are re-applied and saved when the store can
/// write again (`reloadIfKeyUnavailable()`), so a revoke or pause isn't undone by a
/// reload. They are lost only if the app quits first; callers are told (`false`).
public final class TrustStore: @unchecked Sendable {
    private let url: URL
    private let authenticator: StateAuthenticator
    /// Treat a missing file as tampering once this device has written one (the host's
    /// client list, whose file also carries the pause flag).
    private let missingFileIsProblem: Bool
    private let lock = NSLock()
    private var peers: [String: TrustedPeer] = [:]
    private var flags: [String: Bool] = [:]
    private var currentProblem: TrustStoreProblem?
    /// Generation of the file loaded or last written.
    private var generation: UInt64 = 0
    /// Changes made while saving failed, re-applied after a successful reload.
    private var unsavedRemovals: Set<String> = []
    private var unsavedFlags: [String: Bool] = [:]

    public static let didChange = Notification.Name("FarhandTrustStoreDidChange")
    static let format = "farhand-trust-v2"

    /// Devices allowed to control this Mac (host role). Kept apart from `hosts`
    /// so pairing *to* a Mac never lets that Mac control this one.
    public static func clients(in dir: URL = FarhandPaths.supportDirectory, authenticator: StateAuthenticator = .keychain) -> TrustStore {
        TrustStore(url: dir.appendingPathComponent("trusted-clients.json"), authenticator: authenticator, missingFileIsProblem: true)
    }

    /// Macs this device can control (client role).
    public static func hosts(in dir: URL = FarhandPaths.supportDirectory, authenticator: StateAuthenticator = .keychain) -> TrustStore {
        TrustStore(url: dir.appendingPathComponent("trusted-hosts.json"), authenticator: authenticator)
    }

    /// `authenticator` defaults to a process-local key (tests): production code uses
    /// `clients()` / `hosts()`, which use the keychain.
    public init(url: URL, authenticator: StateAuthenticator = .processLocal, missingFileIsProblem: Bool = false) {
        self.url = url
        self.authenticator = authenticator
        self.missingFileIsProblem = missingFileIsProblem
        lock.lock()
        loadLocked()
        lock.unlock()
    }

    /// Why the file on disk wasn't loaded, if it wasn't.
    public var problem: TrustStoreProblem? {
        lock.lock(); defer { lock.unlock() }
        return currentProblem
    }

    /// Re-reads the file (e.g. after the keychain was unlocked). Unsaved removals and
    /// flags are re-applied on top and saved.
    public func reload() {
        lock.lock()
        peers = [:]
        flags = [:]
        currentProblem = nil
        loadLocked()
        reapplyUnsavedLocked()
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Retries a store that started without its key (`.keyUnavailable`, e.g. a locked
    /// keychain). Cheap no-op otherwise; apps call it periodically and on unlock.
    /// Returns true if the store just recovered.
    @discardableResult
    public func reloadIfKeyUnavailable() -> Bool {
        lock.lock()
        guard case .keyUnavailable = currentProblem else { lock.unlock(); return false }
        lock.unlock()
        reload()
        return problem == nil
    }

    /// True while some change exists only in memory.
    public var hasUnsavedChanges: Bool {
        lock.lock(); defer { lock.unlock() }
        return !unsavedRemovals.isEmpty || !unsavedFlags.isEmpty
    }

    private func reapplyUnsavedLocked() {
        guard canWriteLocked, !unsavedRemovals.isEmpty || !unsavedFlags.isEmpty else { return }
        for id in unsavedRemovals { peers.removeValue(forKey: id) }
        for (k, v) in unsavedFlags { flags[k] = v }
        if persistLocked() {
            unsavedRemovals = []
            unsavedFlags = [:]
        }
    }

    public var all: [TrustedPeer] {
        lock.lock(); defer { lock.unlock() }
        return peers.values.sorted { $0.pairedAt > $1.pairedAt }
    }

    public func peer(_ id: String) -> TrustedPeer? {
        lock.lock(); defer { lock.unlock() }
        return peers[id]
    }

    public func key(for id: String) -> Data? { peer(id)?.ed25519 }

    /// Trusts `p` if it is well formed and the change could be saved; returns false otherwise.
    @discardableResult
    public func add(_ p: TrustedPeer) -> Bool {
        // A device id is bound to its key; never accept a different key for an existing id.
        guard p.isWellFormed else { return false }
        lock.lock()
        guard canWriteLocked else { lock.unlock(); return false }
        let old = peers[p.deviceID]
        peers[p.deviceID] = p
        let ok = persistLocked()
        if !ok { peers[p.deviceID] = old } else { unsavedRemovals.remove(p.deviceID) }
        lock.unlock()
        if ok { NotificationCenter.default.post(name: Self.didChange, object: self) }
        return ok
    }

    /// Always removed from memory (removing trust is safe); returns false if it couldn't
    /// be saved. An unsaved removal is retried on the next successful save or reload.
    @discardableResult
    public func remove(_ id: String) -> Bool {
        lock.lock()
        peers.removeValue(forKey: id)
        unsavedRemovals.insert(id)
        let ok = canWriteLocked && persistLocked()
        if ok { unsavedRemovals = [] }
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return ok
    }

    public func flag(_ name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return flags[name] ?? false
    }

    /// The names of the flags that are set and start with `prefix`, sorted.
    public func flagNames(withPrefix prefix: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return flags.filter { $0.value && $0.key.hasPrefix(prefix) }.map(\.key).sorted()
    }

    /// Sets the flag in memory at once; returns false if it couldn't be saved. An
    /// unsaved value is retried on the next successful save or reload, so e.g. a pause
    /// set while the keychain is locked isn't undone when the store recovers.
    @discardableResult
    public func setFlag(_ name: String, _ value: Bool) -> Bool {
        lock.lock()
        flags[name] = value
        unsavedFlags[name] = value
        let ok = canWriteLocked && persistLocked()
        if ok { unsavedFlags = [:] }
        lock.unlock()
        return ok
    }

    // MARK: storage

    private struct Envelope: Codable {
        var format: String
        var payload: Data
        var mac: Data
    }

    private struct Payload: Codable {
        var peers: [TrustedPeer]
        var flags: [String: Bool]
        /// Write counter (absent in files from before rollback protection: generation 0).
        var generation: UInt64?
    }

    private var label: String { url.lastPathComponent }

    private var canWriteLocked: Bool {
        if case .keyUnavailable = currentProblem { return false }
        return true
    }

    private func loadLocked() {
        guard FileManager.default.fileExists(atPath: url.path) else {
            // No file, but this device has written one before: it was deleted (which
            // would also clear the pause flag). Say so instead of starting silently empty.
            // (Not for the client's host list: an iOS reinstall deletes the file but keeps
            // the keychain, and losing that list grants nothing.)
            guard missingFileIsProblem else { return }
            do {
                if let g = try authenticator.generation(for: url), g > 0 { currentProblem = .rejected(.missingFile) }
            } catch {
                currentProblem = .keyUnavailable(String(describing: error))
            }
            return
        }
        guard let data = try? Data(contentsOf: url) else { return reject(.unreadable) }
        let decoder = JSONDecoder()
        if let env = try? decoder.decode(Envelope.self, from: data), env.format == Self.format {
            let key: SymmetricKey?
            do { key = try authenticator.existingKey() } catch {
                currentProblem = .keyUnavailable(String(describing: error))
                return
            }
            // A signed file but no key: the keychain item was removed or reset.
            guard let key else { return reject(.missingKey) }
            guard StateAuthenticator.verify(env.payload, label: label, mac: env.mac, key: key) else { return reject(.badMAC) }
            guard let payload = try? decoder.decode(Payload.self, from: env.payload) else { return reject(.malformed) }
            guard let map = Self.validated(payload.peers) else { return reject(.invalidEntries) }
            let fileGeneration = payload.generation ?? 0
            let recorded: UInt64?
            do { recorded = try authenticator.generation(for: url) } catch {
                currentProblem = .keyUnavailable(String(describing: error))
                return
            }
            // No counter, but a file this device signed: every such file was written with
            // one (see `persistLocked`), so the counter item was removed. Without it any
            // older signed copy would pass as current (one that still lists a revoked
            // device, or has no pause): fail closed, visibly. Only a file from before
            // generations existed (never released) is taken as the first.
            if recorded == nil, fileGeneration > 0 { return reject(.missingCounter) }
            // Older than the last file this device wrote: a replayed copy.
            if let recorded, fileGeneration < recorded { return reject(.rollback) }
            // Equal is the normal case; newer means the last write's counter update failed.
            if recorded != fileGeneration { try? authenticator.setGeneration(fileGeneration, for: url) }
            generation = fileGeneration
            peers = map
            flags = payload.flags
        } else if let legacy = try? decoder.decode([TrustedPeer].self, from: data) {
            #if DEBUG
            // Development convenience: adopt a pre-HMAC file once and re-save it signed.
            // Release builds can't tell a legacy file from a planted one, so they reject it.
            guard let map = Self.validated(legacy) else { return reject(.invalidEntries) }
            peers = map
            _ = persistLocked()
            #else
            _ = legacy
            reject(.legacyFormat)
            #endif
        } else {
            reject(.malformed)
        }
    }

    /// Fail closed: start empty, keep the evidence next to the original, report it.
    /// An earlier `.rejected` file is never overwritten: the first one is usually the
    /// valuable one (the real list, refused by a build that couldn't verify it), and a
    /// second rejection must not destroy it. Later ones get a timestamp.
    private func reject(_ reason: TrustStoreProblem.Reason) {
        peers = [:]
        flags = [:]
        currentProblem = .rejected(reason)
        var aside = url.appendingPathExtension("rejected")
        if FileManager.default.fileExists(atPath: aside.path) {
            aside = url.appendingPathExtension("rejected-\(Int(Date().timeIntervalSince1970 * 1000))")
        }
        try? FileManager.default.moveItem(at: url, to: aside)
    }

    /// Every entry well formed and no duplicate ids; otherwise nil.
    static func validated(_ list: [TrustedPeer]) -> [String: TrustedPeer]? {
        var map: [String: TrustedPeer] = [:]
        for p in list {
            guard p.isWellFormed, map[p.deviceID] == nil else { return nil }
            map[p.deviceID] = p
        }
        return map
    }

    private func persistLocked() -> Bool {
        do {
            let key = try authenticator.key()
            // The counter must exist before a file does: a signed file without one is
            // rejected on load, so a write that can't record it fails here instead of
            // leaving such a file behind. A new counter starts at the current time, not
            // at zero: whenever one is created (first use, or after it was deleted) it is
            // already above every file written before, so no older copy can pass as newer.
            let recorded = try authenticator.generation(for: url)
            var base = max(generation, recorded ?? 0)
            if recorded == nil {
                base = max(base, Clock.nowMs)
                try authenticator.setGeneration(base, for: url)
            }
            let next = base + 1
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let payload = try encoder.encode(Payload(peers: peers.values.sorted { $0.deviceID < $1.deviceID }, flags: flags,
                                                     generation: next))
            let env = Envelope(format: Self.format, payload: payload,
                               mac: StateAuthenticator.mac(payload, label: label, key: key))
            // 0600, written to a temp file and renamed into place.
            do { try FileKeyStore(url: url).save(try encoder.encode(env)) } catch {
                // A counter made just now, for a file that was never written, would read as
                // "the list was deleted" at the next launch: take it back.
                if recorded == nil { authenticator.forgetGeneration(for: url) }
                throw error
            }
            generation = next
            // File first, counter second: if this fails the file is still accepted (newer
            // than the counter) and the counter catches up on the next load.
            try? authenticator.setGeneration(next, for: url)
            return true
        } catch {
            return false
        }
    }
}
