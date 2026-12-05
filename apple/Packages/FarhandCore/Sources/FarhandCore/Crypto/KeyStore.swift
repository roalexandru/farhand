import Foundation
import os
import Security

/// Persists a small secret blob (the 64-byte device key, the 32-byte state MAC key).
///
/// Contract (security review F-30): `load()` returns nil **only** when the item
/// definitely does not exist. Any other failure (keychain locked, missing
/// entitlement, I/O error) throws, so callers never mistake an error for "no key"
/// and silently generate a new identity.
public protocol KeyStore: Sendable {
    func load() throws -> Data?
    func save(_ data: Data) throws
    func delete() throws
}

public enum KeyStoreError: Error, Equatable {
    case keychain(OSStatus)
    case io(String)
    /// The key file's permissions are looser than 0600 (debug file store only).
    case insecureFile(String)
    /// A login-keychain item with Farhand's name that Farhand didn't create: readable by
    /// any app, or not partitioned to Farhand's team (planted by another process).
    case untrustedItem(String)

    /// The keychain can't be used at all by this process (no entitlement / no
    /// keychain), as opposed to a transient failure such as a locked keychain.
    public var isKeychainUnavailable: Bool {
        guard case .keychain(let s) = self else { return false }
        return s == errSecMissingEntitlement || s == errSecNotAvailable || s == errSecNoSuchKeychain
    }
}

/// Generic-password keychain item, device-only, never synced.
///
/// On macOS the data-protection keychain needs an `application-identifier` /
/// `keychain-access-groups` entitlement, which a Developer ID build only has with a
/// provisioning profile. Without it (security review F-02):
/// - `legacyFallback == true`: the item goes into the login (file-based) keychain.
///   Items added there without an explicit `kSecAttrAccess` get an ACL that trusts
///   only the creating app's designated requirement, so other processes trigger a
///   user prompt instead of reading the key silently.
/// - `legacyFallback == false`: every call throws `errSecMissingEntitlement`
///   without touching the keychain, and the caller decides (see `DefaultKeyStore`).
///
/// Legacy backend hardening (verification of F-01/F-02): every query and add is pinned
/// to the user's *login* keychain by path, so another process can't redirect Farhand
/// with `security list-keychains -s` (search order) or `security default-keychain -s`
/// (where new items go). An item that is found must also look like Farhand made it:
/// no "any application may read" ACL, and (in a team-signed build) partitioned to
/// Farhand's team only. Same-user code can add login-keychain items, but can't give
/// one Farhand's team partition without the user's keychain password. A failing item
/// throws `untrustedItem` instead of being used.
public struct KeychainKeyStore: KeyStore {
    public let service: String
    public let account: String
    public let legacyFallback: Bool

    public init(service: String = "ai.pmnotes.farhand.identity", account: String = "device-key-v1", legacyFallback: Bool = false) {
        self.service = service
        self.account = account
        self.legacyFallback = legacyFallback
    }

    enum Backend: Equatable { case dataProtection, legacy, unavailable }

    var backend: Backend {
        #if os(macOS)
        if Self.hasDataProtectionEntitlement { return .dataProtection }
        return legacyFallback ? .legacy : .unavailable
        #else
        return .dataProtection
        #endif
    }

    #if os(macOS)
    /// Decided from the code signature rather than by probing: an unentitled
    /// process can *read* the data-protection keychain (it reports "not found") but
    /// not write it, so probing would make the store flip between backends.
    static let hasDataProtectionEntitlement: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        for key in ["com.apple.application-identifier", "application-identifier", "keychain-access-groups"] {
            if SecTaskCopyValueForEntitlement(task, key as CFString, nil) != nil { return true }
        }
        return false
    }()
    #endif

    /// The query that identifies this item. For the legacy backend it is restricted to
    /// the login keychain (search list) and, when `forAdd`, creates the item there.
    func base(forAdd: Bool = false) throws -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        switch backend {
        case .dataProtection:
            #if os(macOS)
            q[kSecUseDataProtectionKeychain as String] = true
            #endif
        case .legacy:
            #if os(macOS)
            let login = try LegacyKeychain.api.loginKeychain()
            if forAdd { q[kSecUseKeychain as String] = login } else { q[kSecMatchSearchList as String] = [login] }
            #endif
        case .unavailable:
            throw KeyStoreError.keychain(errSecMissingEntitlement)
        }
        return q
    }

    public func load() throws -> Data? {
        var q = try base()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        if backend == .legacy { q[kSecReturnRef as String] = true }
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
        if backend == .legacy {
            guard let dict = out as? [String: Any], let data = dict[kSecValueData as String] as? Data else {
                throw KeyStoreError.keychain(errSecDecode)
            }
            #if os(macOS)
            try LegacyKeychain.verify(dict[kSecValueRef as String] as CFTypeRef?, label: "\(service)/\(account)")
            #endif
            return data
        }
        guard let data = out as? Data else { throw KeyStoreError.keychain(errSecDecode) }
        return data
    }

    /// The query `exists()` runs: attributes only. It never asks for the item's data, so
    /// the secret isn't decrypted, copied into this process or shown to anyone who can
    /// watch it, just to learn that there is one.
    func existenceQuery() throws -> [String: Any] {
        var q = try base()
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return q
    }

    /// Whether the item exists, without reading it (and so without any prompt).
    public func exists() -> Bool {
        guard let q = try? existenceQuery() else { return false }
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// Add, or update in place if the item exists. Never deletes first, so a failed
    /// write can't destroy the existing key (F-30). An existing legacy item is only
    /// updated if it passes the same checks as `load()`.
    public func save(_ data: Data) throws {
        var add = try base(forAdd: true)
        add[kSecValueData as String] = data
        if backend == .dataProtection {
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let q = try base()
            if backend == .legacy { _ = try load() }   // throws for an item Farhand didn't create
            status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
    }

    public func delete() throws {
        let status = SecItemDelete(try base() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyStoreError.keychain(status) }
    }

    /// Human-readable backend, for the startup log (F-02: say which store is in use).
    public var backendDescription: String {
        switch backend {
        case .dataProtection: "data-protection keychain"
        case .legacy: "login keychain (pinned, item checks on)"
        case .unavailable: "none (no keychain entitlement, no legacy fallback)"
        }
    }
}

#if os(macOS)
/// The file-based keychain calls needed to pin the login keychain and inspect an
/// item's ACL. They are deprecated (Apple wants the data-protection keychain, which a
/// Developer ID build only gets with a provisioning profile, see docs/setup.md), so
/// they live behind a protocol whose witnesses are marked deprecated: that keeps the
/// build free of deprecation warnings without hiding which APIs are used.
protocol LegacyKeychainAPI: Sendable {
    /// `ref` as a keychain item, or nil if it is something else.
    func item(_ ref: CFTypeRef) -> SecKeychainItem?
    func loginKeychain() throws -> SecKeychain
    func path(of item: SecKeychainItem) throws -> String
    func path(of keychain: SecKeychain) throws -> String
    /// (anyAppCanRead, partitions or nil when the item has no partition list)
    func accessSummary(of item: SecKeychainItem) throws -> (anyAppCanRead: Bool, partitions: [String]?)
}

enum LegacyKeychain {
    static let api: LegacyKeychainAPI = LegacyKeychainShim()

    /// Farhand's team id from its own code signature; nil for unsigned / ad-hoc builds,
    /// which then skip the partition check (they have no team to compare against).
    static let ownTeamID: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// Throws `untrustedItem` unless `ref` is a login-keychain item that only Farhand can read.
    static func verify(_ ref: CFTypeRef?, label: String, teamID: String? = ownTeamID) throws {
        guard let ref, let item = api.item(ref) else { throw KeyStoreError.untrustedItem("\(label): no item reference") }
        let login = try api.path(of: try api.loginKeychain())
        guard try api.path(of: item) == login else { throw KeyStoreError.untrustedItem("\(label): not in the login keychain") }
        let summary = try api.accessSummary(of: item)
        if let problem = trustProblem(anyAppCanRead: summary.anyAppCanRead, partitions: summary.partitions, teamID: teamID) {
            throw KeyStoreError.untrustedItem("\(label): \(problem)")
        }
    }

    /// Pure policy, unit-tested: why an item with this access summary isn't Farhand's, or nil.
    static func trustProblem(anyAppCanRead: Bool, partitions: [String]?, teamID: String?) -> String? {
        if anyAppCanRead { return "readable by any application" }
        guard let teamID else { return nil }
        guard let partitions, !partitions.isEmpty else { return "no partition list" }
        // Our team must be there (only Farhand's signature, or the user's keychain
        // password, can put it there), and nothing else but Apple's own partition.
        let ours = "teamid:\(teamID)"
        guard partitions.contains(ours), partitions.allSatisfy({ $0 == ours || $0 == "apple:" }) else {
            return "partitioned to \(partitions.joined(separator: ","))"
        }
        return nil
    }
}

struct LegacyKeychainShim {}

extension LegacyKeychainShim: LegacyKeychainAPI {
    @available(macOS, deprecated: 10.10)
    func item(_ ref: CFTypeRef) -> SecKeychainItem? {
        guard CFGetTypeID(ref) == SecKeychainItemGetTypeID() else { return nil }
        return (ref as! SecKeychainItem)   // type checked above
    }

    @available(macOS, deprecated: 10.10)
    func loginKeychain() throws -> SecKeychain {
        // The real home directory, not a container's.
        guard let pw = getpwuid(getuid()) else { throw KeyStoreError.keychain(errSecNoSuchKeychain) }
        let dir = String(cString: pw.pointee.pw_dir) + "/Library/Keychains/"
        for name in ["login.keychain-db", "login.keychain"] where FileManager.default.fileExists(atPath: dir + name) {
            var kc: SecKeychain?
            let status = SecKeychainOpen(dir + name, &kc)
            guard status == errSecSuccess, let kc else { throw KeyStoreError.keychain(status) }
            return kc
        }
        throw KeyStoreError.keychain(errSecNoSuchKeychain)
    }

    @available(macOS, deprecated: 10.10)
    func path(of item: SecKeychainItem) throws -> String {
        var kc: SecKeychain?
        let status = SecKeychainItemCopyKeychain(item, &kc)
        guard status == errSecSuccess, let kc else { throw KeyStoreError.keychain(status) }
        return try path(of: kc)
    }

    @available(macOS, deprecated: 10.10)
    func path(of keychain: SecKeychain) throws -> String {
        var length = UInt32(PATH_MAX)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let status = SecKeychainGetPath(keychain, &length, &buffer)
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
        return String(cString: buffer)
    }

    @available(macOS, deprecated: 10.10)
    func accessSummary(of item: SecKeychainItem) throws -> (anyAppCanRead: Bool, partitions: [String]?) {
        var access: SecAccess?
        var status = SecKeychainItemCopyAccess(item, &access)
        guard status == errSecSuccess, let access else { throw KeyStoreError.keychain(status) }
        var list: CFArray?
        status = SecAccessCopyACLList(access, &list)
        guard status == errSecSuccess, let acls = list as? [SecACL] else { throw KeyStoreError.keychain(status) }
        let readAuths: Set<String> = [kSecACLAuthorizationDecrypt as String, kSecACLAuthorizationAny as String,
                                      kSecACLAuthorizationExportClear as String, kSecACLAuthorizationExportWrapped as String]
        var anyApp = false
        var partitions: [String]?
        for acl in acls {
            let auths = Set((SecACLCopyAuthorizations(acl) as? [String]) ?? [])
            var apps: CFArray?
            var desc: CFString?
            var prompt = SecKeychainPromptSelector()
            guard SecACLCopyContents(acl, &apps, &desc, &prompt) == errSecSuccess else { continue }
            if !auths.isDisjoint(with: readAuths), apps == nil { anyApp = true }
            if auths.contains(kSecACLAuthorizationPartitionID as String), let desc {
                partitions = Self.partitions(fromHexPlist: desc as String)
            }
        }
        return (anyApp, partitions)
    }

    /// The partition ACL's description is a hex-encoded plist: {"Partitions": [...]}.
    static func partitions(fromHexPlist hex: String) -> [String]? {
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.utf8.count / 2)
        var it = hex.utf8.makeIterator()
        while let hi = it.next(), let lo = it.next() {
            guard let h = hexValue(hi), let l = hexValue(lo) else { return nil }
            bytes.append(h << 4 | l)
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(bytes), format: nil) as? [String: Any] else { return nil }
        return plist["Partitions"] as? [String]
    }

    private static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): c - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}
#endif

/// File with 0600 permissions. Only used by DEBUG builds that can't reach the
/// keychain (unsigned development builds); release builds never read or write it.
public struct FileKeyStore: KeyStore {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() throws -> Data? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        // Refuse a key file others could have read or written.
        if let perms = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber,
           perms.intValue & 0o077 != 0 {
            throw KeyStoreError.insecureFile(url.path)
        }
        do { return try Data(contentsOf: url) } catch { throw KeyStoreError.io(String(describing: error)) }
    }

    /// Writes a temp file created 0600 from the start (no write-then-chmod window),
    /// then renames it over the destination.
    public func save(_ data: Data) throws {
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw KeyStoreError.io(String(describing: error))
        }
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw KeyStoreError.io("open: errno \(errno)") }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        let synced = fsync(fd) == 0
        close(fd)
        guard written == data.count, synced, rename(tmp.path, url.path) == 0 else {
            unlink(tmp.path)
            throw KeyStoreError.io("write/rename: errno \(errno)")
        }
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }

    public func delete() throws {
        try? FileManager.default.removeItem(at: url)
    }
}

/// In-memory store for tests and previews.
public final class InMemoryKeyStore: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    /// When set, every call throws this (simulates a locked or broken keychain).
    public var failure: KeyStoreError?

    public init(_ data: Data? = nil) { self.data = data }

    public func load() throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        if let failure { throw failure }
        return data
    }

    public func save(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        if let failure { throw failure }
        self.data = data
    }

    public func delete() throws {
        lock.lock(); defer { lock.unlock() }
        if let failure { throw failure }
        data = nil
    }
}

/// The keychain, plus (DEBUG builds only) a 0600 file used solely when the keychain
/// is *unavailable* to this process (F-02, F-30):
/// - a keychain that says "not found" means not found; a planted file is never adopted;
/// - transient keychain errors (e.g. locked) propagate; they never fall through to
///   the file or to "no key";
/// - release builds have no file store at all (`file == nil`).
public struct DefaultKeyStore: KeyStore {
    let keychain: KeyStore
    let file: KeyStore?

    public init(keychain: KeyStore, file: KeyStore?) {
        self.keychain = keychain
        self.file = file
    }

    /// The device identity store.
    public static func make() -> DefaultKeyStore {
        make(service: "ai.pmnotes.farhand.identity", account: "device-key-v1", fileName: identityFileName)
    }

    static let identityFileName = "device-key-v1.bin"

    public static func make(service: String, account: String, fileName: String) -> DefaultKeyStore {
        #if DEBUG
        // Debug builds use the file when the keychain is unavailable, unless
        // FARHAND_KEYCHAIN_LEGACY=1 asks to exercise the release (login keychain) path.
        let legacy = ProcessInfo.processInfo.environment["FARHAND_KEYCHAIN_LEGACY"] == "1"
        let store = DefaultKeyStore(keychain: KeychainKeyStore(service: service, account: account, legacyFallback: legacy),
                                    file: FileKeyStore(url: FarhandPaths.supportDirectory.appendingPathComponent(fileName)))
        #else
        // A plaintext key left by an older build (F-02) is never read in release; remove it,
        // and remember that we did so the app can explain the new identity.
        let old = FarhandPaths.supportDirectory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: old.path), (try? FileManager.default.removeItem(at: old)) != nil {
            LegacyKeyFiles.noteRemoved(fileName)
        }
        let store = DefaultKeyStore(keychain: KeychainKeyStore(service: service, account: account, legacyFallback: true), file: nil)
        #endif
        store.logBackendOnce(service: service, account: account)
        return store
    }

    /// F-02: record which store a build actually uses (visible in Console / `log show`).
    private func logBackendOnce(service: String, account: String) {
        guard LegacyKeyFiles.firstLog(for: "\(service)/\(account)") else { return }
        let backend = (keychain as? KeychainKeyStore)?.backendDescription ?? String(describing: type(of: keychain))
        let fallback = file == nil ? "none" : "0600 file (debug, only if the keychain is unavailable)"
        Logger(subsystem: "ai.pmnotes.farhand", category: "keystore")
            .notice("\(service, privacy: .public)/\(account, privacy: .public): \(backend, privacy: .public); file fallback: \(fallback, privacy: .public)")
    }

    /// True if this launch deleted a plaintext device key left by an older release build,
    /// i.e. the device identity was (or is about to be) replaced (F-02 upgrade).
    public static var removedLegacyIdentityFile: Bool { LegacyKeyFiles.wasRemoved(identityFileName) }

    private func route<T>(_ op: (KeyStore) throws -> T) throws -> T {
        do {
            return try op(keychain)
        } catch let e as KeyStoreError where e.isKeychainUnavailable {
            guard let file else { throw e }
            return try op(file)
        }
    }

    public func load() throws -> Data? { try route { try $0.load() } }
    public func save(_ data: Data) throws { try route { try $0.save(data) } }
    public func delete() throws { try route { try $0.delete() } }
}

/// Process-wide bookkeeping for `DefaultKeyStore.make`.
enum LegacyKeyFiles {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var removed: Set<String> = []
    nonisolated(unsafe) private static var logged: Set<String> = []

    static func noteRemoved(_ name: String) { lock.withLock { _ = removed.insert(name) } }
    static func wasRemoved(_ name: String) -> Bool { lock.withLock { removed.contains(name) } }
    static func firstLog(for key: String) -> Bool { lock.withLock { logged.insert(key).inserted } }
}

public enum FarhandPaths {
    /// ~/Library/Application Support/Farhand (macOS) or the app container equivalent (iOS).
    /// Debug builds on macOS use `Farhand-Debug`: the Mac app isn't sandboxed, so a Debug
    /// build (or `swift test`) would otherwise share the installed app's folder. It can't
    /// verify the installed app's paired-device lists (their key is in the keychain), so it
    /// set them aside and wrote its own, which cost a Mac its pairings (2026-11-28).
    public static var folderName: String {
        #if DEBUG && os(macOS)
        "Farhand-Debug"
        #else
        "Farhand"
        #endif
    }

    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
