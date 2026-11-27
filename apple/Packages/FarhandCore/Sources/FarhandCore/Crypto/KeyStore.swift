import Foundation
import Security

/// Persists the 64-byte private key blob.
public protocol KeyStore: Sendable {
    func load() throws -> Data?
    func save(_ data: Data) throws
    func delete() throws
}

public enum KeyStoreError: Error {
    case keychain(OSStatus)
    case io(Error)
}

/// Keychain (data-protection keychain on macOS), device-only, never synced.
public struct KeychainKeyStore: KeyStore {
    public let service: String
    public let account: String

    public init(service: String = "ai.pmnotes.farhand.identity", account: String = "device-key-v1") {
        self.service = service
        self.account = account
    }

    private var base: [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }

    public func load() throws -> Data? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
        return out as? Data
    }

    public func save(_ data: Data) throws {
        try? delete()
        var q = base
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
    }

    public func delete() throws {
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyStoreError.keychain(status) }
    }
}

/// File in Application Support with 0600 permissions. Used when the keychain is
/// unavailable (unsigned development builds lack the keychain entitlement).
public struct FileKeyStore: KeyStore {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try Data(contentsOf: url) } catch { throw KeyStoreError.io(error) }
    }

    public func save(_ data: Data) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw KeyStoreError.io(error)
        }
    }

    public func delete() throws {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Keychain first; falls back to a file if the keychain refuses (missing entitlement).
public struct DefaultKeyStore: KeyStore {
    let keychain: KeychainKeyStore
    let file: FileKeyStore

    public static func make() -> DefaultKeyStore {
        let dir = FarhandPaths.supportDirectory
        return DefaultKeyStore(keychain: KeychainKeyStore(), file: FileKeyStore(url: dir.appendingPathComponent("device-key-v1.bin")))
    }

    public func load() throws -> Data? {
        if let d = try? keychain.load() { return d }
        return try file.load()
    }

    public func save(_ data: Data) throws {
        do {
            try keychain.save(data)
            try? file.delete()
        } catch KeyStoreError.keychain(let status) where status == errSecMissingEntitlement || status == errSecNotAvailable
            || status == errSecInteractionNotAllowed || status == -34018 {
            try file.save(data)
        }
    }

    public func delete() throws {
        try? keychain.delete()
        try file.delete()
    }
}

public enum FarhandPaths {
    /// ~/Library/Application Support/Farhand (macOS) or the app container equivalent (iOS).
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Farhand", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
