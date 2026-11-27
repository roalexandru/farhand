import Foundation
import Security
import XCTest
@testable import FarhandCore

/// Security review F-02 / F-30: key storage never treats an error as "no key" and
/// never adopts a key file unless the keychain is unavailable (DEBUG only).
final class KeyStorageTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func blob(_ id: DeviceIdentity) -> Data {
        id.signingKey.rawRepresentation + id.agreementKey.rawRepresentation
    }

    // MARK: DefaultKeyStore routing

    func testKeychainNotFoundDoesNotAdoptPlantedFile() throws {
        let file = InMemoryKeyStore(blob(.generate()))   // "planted" file
        let store = DefaultKeyStore(keychain: InMemoryKeyStore(), file: file)
        XCTAssertNil(try store.load(), "keychain says not found: the file must be ignored")
    }

    func testTransientKeychainErrorPropagatesInsteadOfFallingBack() {
        let keychain = InMemoryKeyStore()
        keychain.failure = .keychain(errSecInteractionNotAllowed)
        let file = InMemoryKeyStore(blob(.generate()))
        let store = DefaultKeyStore(keychain: keychain, file: file)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? KeyStoreError, .keychain(errSecInteractionNotAllowed)) }
        XCTAssertThrowsError(try store.save(Data(count: 64)))
        XCTAssertNotNil(try file.load(), "a locked keychain must not divert writes to the file")
    }

    func testUnavailableKeychainUsesFileOnlyWhenOneIsConfigured() throws {
        let keychain = InMemoryKeyStore()
        keychain.failure = .keychain(errSecMissingEntitlement)
        let file = InMemoryKeyStore()
        let debug = DefaultKeyStore(keychain: keychain, file: file)
        try debug.save(Data([1, 2, 3]))
        XCTAssertEqual(try debug.load(), Data([1, 2, 3]))

        // Release configuration: no file store, so the failure is loud.
        let release = DefaultKeyStore(keychain: keychain, file: nil)
        XCTAssertThrowsError(try release.load()) { XCTAssertEqual($0 as? KeyStoreError, .keychain(errSecMissingEntitlement)) }
        XCTAssertThrowsError(try release.save(Data([1])))
    }

    func testUnavailableClassification() {
        XCTAssertTrue(KeyStoreError.keychain(errSecMissingEntitlement).isKeychainUnavailable)
        XCTAssertTrue(KeyStoreError.keychain(errSecNotAvailable).isKeychainUnavailable)
        XCTAssertFalse(KeyStoreError.keychain(errSecInteractionNotAllowed).isKeychainUnavailable)
        XCTAssertFalse(KeyStoreError.keychain(errSecAuthFailed).isKeychainUnavailable)
        XCTAssertFalse(KeyStoreError.io("x").isKeychainUnavailable)
    }

    func testKeychainWithoutEntitlementOrFallbackRefusesWithoutTouchingKeychain() throws {
        #if os(macOS)
        // `swift test` binaries carry no application-identifier entitlement.
        try XCTSkipIf(KeychainKeyStore.hasDataProtectionEntitlement, "test runner is entitled")
        let kc = KeychainKeyStore(service: "ai.pmnotes.farhand.test.\(UUID())", account: "x", legacyFallback: false)
        XCTAssertEqual(kc.backend, .unavailable)
        XCTAssertThrowsError(try kc.load()) { XCTAssertEqual($0 as? KeyStoreError, .keychain(errSecMissingEntitlement)) }
        XCTAssertEqual(KeychainKeyStore(legacyFallback: true).backend, .legacy)
        #endif
    }

    // MARK: DeviceIdentity.loadOrCreate

    func testLoadOrCreateDoesNotRegenerateOnStoreError() {
        let store = InMemoryKeyStore()
        store.failure = .keychain(errSecInteractionNotAllowed)
        XCTAssertThrowsError(try DeviceIdentity.loadOrCreate(store: store))
        store.failure = nil
        XCTAssertNil(try store.load(), "nothing may be written after a failed load")
    }

    func testLoadOrCreateRefusesMalformedBlob() {
        let store = InMemoryKeyStore(Data(count: 10))
        XCTAssertThrowsError(try DeviceIdentity.loadOrCreate(store: store)) {
            XCTAssertEqual($0 as? DeviceIdentityError, .malformedKey(byteCount: 10))
        }
        XCTAssertEqual(try store.load(), Data(count: 10), "the existing blob must not be overwritten")
    }

    func testLoadOrCreateCreatesOnceThenReloads() throws {
        let store = InMemoryKeyStore()
        let a = try DeviceIdentity.loadOrCreate(store: store)
        let b = try DeviceIdentity.loadOrCreate(store: store)
        XCTAssertEqual(a.deviceID, b.deviceID)
    }

    // MARK: FileKeyStore

    func testFileKeyStoreWritesOwnerOnlyAndRoundTrips() throws {
        let url = dir.appendingPathComponent("k.bin")
        let store = FileKeyStore(url: url)
        try store.save(Data([9, 9]))
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(perms?.intValue, 0o600)
        XCTAssertEqual(try store.load(), Data([9, 9]))
        try store.save(Data([7]))   // replaces in place
        XCTAssertEqual(try store.load(), Data([7]))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertEqual(leftovers, [])
    }

    func testFileKeyStoreRefusesLoosePermissions() throws {
        let url = dir.appendingPathComponent("k.bin")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(count: 64).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertThrowsError(try FileKeyStore(url: url).load()) {
            XCTAssertEqual($0 as? KeyStoreError, .insecureFile(url.path))
        }
    }
}
