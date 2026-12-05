import Foundation
import LocalAuthentication
import Security

/// A paired Mac's login password, saved on this device for the Unlock button, only when
/// the user ticks "Save". What it promises:
/// - Kept in this device's Keychain, never synced or backed up (`…ThisDeviceOnly`), and
///   deleted when the Mac is forgotten (`ClientDirectory.forget`).
/// - Every use needs the device's owner. On iOS (and a Mac build with the data-protection
///   keychain) the Keychain itself enforces it: Face ID / Touch ID for the fingers or face
///   enrolled when it was saved (`.biometryCurrentSet`, so a newly added face or finger
///   can't use it), or the device passcode on a device without biometrics. A Developer ID
///   Mac build without that entitlement keeps it in the login keychain, readable only by
///   Farhand (see `KeychainKeyStore`), and asks for Touch ID or the Mac's password first.
///   On that build the question is asked by Farhand (`LAContext.evaluatePolicy`), not
///   enforced by the keychain: the login keychain can't tie an item to biometrics, so
///   code running as Farhand could read the item without asking. Only the
///   data-protection keychain closes that, and a Developer ID app gets it only with a
///   provisioning profile from the owner's Apple developer account (docs/setup.md).
/// - Never logged; the value only leaves the Keychain to be typed into the Mac's lock
///   screen over the session's encrypted data channel.
public enum SavedMacPasswords {
    #if DEBUG
    static let service = "ai.pmnotes.farhand.mac-password.debug"
    #else
    static let service = "ai.pmnotes.farhand.mac-password"
    #endif

    /// What the system will ask for, for button titles: "Face ID", "Touch ID", "Optic ID",
    /// or nil when it falls back to the passcode or password.
    public static var biometryName: String? {
        let c = LAContext()
        guard c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        switch c.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return nil
        }
    }

    /// Saving needs a device passcode (or a Mac login password): the Keychain item is
    /// only usable while one is set.
    public static var canSave: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    public enum ReadResult: Sendable, Equatable {
        case password(String)
        /// Nothing saved (or it no longer opens: the enrolled faces or fingers changed).
        case notSaved
        /// The user cancelled or failed Face ID / Touch ID.
        case cancelled
    }

    /// Whether a password is saved for `hostID` (no prompt).
    public static func isSaved(hostID: String) -> Bool {
        // Attributes only on both paths: the password itself is never loaded to answer this.
        if !useKeychainAccessControl { return legacyStore(hostID).exists() }
        var q = baseQuery(hostID)
        q[kSecReturnAttributes as String] = true
        let ctx = LAContext()
        ctx.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = ctx
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// Saves (or replaces) the password for `hostID`.
    public static func save(_ password: String, hostID: String) throws {
        let data = Data(password.utf8)
        guard useKeychainAccessControl else { return try legacyStore(hostID).save(data) }
        delete(hostID: hostID)   // access control can't be changed in place
        let flags: SecAccessControlCreateFlags = biometryName != nil ? .biometryCurrentSet : .devicePasscode
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, flags, &error) else {
            throw KeyStoreError.keychain(errSecParam)
        }
        var add = baseQuery(hostID)
        add[kSecValueData as String] = data
        add[kSecAttrAccessControl as String] = access
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }
    }

    /// Asks for Face ID / Touch ID (or the passcode) with `reason`, then returns the
    /// password. Blocks while the system prompt is up: call it off the main thread.
    public static func read(hostID: String, reason: String) -> ReadResult {
        let ctx = LAContext()
        ctx.localizedReason = reason
        guard useKeychainAccessControl else {
            let store = legacyStore(hostID)
            guard store.exists() else { return .notSaved }
            let policy: LAPolicy = biometryName != nil ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
            let ok = DispatchSemaphore(value: 0)
            var granted = false
            ctx.evaluatePolicy(policy, localizedReason: reason) { success, _ in granted = success; ok.signal() }
            ok.wait()
            guard granted, let data = try? store.load(), let s = String(data: data, encoding: .utf8) else { return granted ? .notSaved : .cancelled }
            return .password(s)
        }
        var q = baseQuery(hostID)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationContext as String] = ctx
        var out: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess:
            guard let data = out as? Data, let s = String(data: data, encoding: .utf8) else { return .notSaved }
            return .password(s)
        case errSecItemNotFound:
            return .notSaved
        case errSecUserCanceled, errSecAuthFailed:
            return .cancelled
        default:
            // E.g. the enrolled faces or fingers changed: the item can never open again.
            delete(hostID: hostID)
            return .notSaved
        }
    }

    public static func delete(hostID: String) {
        if useKeychainAccessControl {
            SecItemDelete(baseQuery(hostID) as CFDictionary)
        } else {
            try? legacyStore(hostID).delete()
        }
    }

    // MARK: -

    private static var useKeychainAccessControl: Bool {
        #if os(macOS)
        KeychainKeyStore.hasDataProtectionEntitlement
        #else
        true
        #endif
    }

    private static func baseQuery(_ hostID: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: hostID,
            kSecAttrSynchronizable as String: false,
        ]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }

    private static func legacyStore(_ hostID: String) -> KeychainKeyStore {
        KeychainKeyStore(service: service, account: hostID, legacyFallback: true)
    }
}
