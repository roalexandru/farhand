import CoreGraphics
import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

/// Client-side leftovers of the first security review: the previews setting (F-12),
/// host names in the metrics log and Macs that revoked this device (F-34).
@MainActor
final class ClientHygieneTests: XCTestCase {
    private var dir: URL!
    private var suite = ""

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hygiene-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SnapshotStore.directory = dir.appendingPathComponent("snapshots", isDirectory: true)
        suite = "farhand-hygiene-\(UUID().uuidString)"
        SnapshotStore.defaults = UserDefaults(suiteName: suite)!
        SessionMetricsLog.url = dir.appendingPathComponent("metrics.jsonl")
    }

    override func tearDown() async throws {
        SnapshotStore.defaults.removePersistentDomain(forName: suite)
        SnapshotStore.defaults = .standard
        try? FileManager.default.removeItem(at: dir)
    }

    private func image() -> CGImage {
        let ctx = CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
        return ctx.makeImage()!
    }

    private func storedFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: SnapshotStore.directory.path)) ?? []).sorted()
    }

    // MARK: F-12

    func testPreviewsAreOnByDefaultAndTurningThemOffDeletesEverything() {
        XCTAssertTrue(SnapshotStore.isEnabled)
        XCTAssertNotNil(SnapshotStore.save(image(), hostID: "aaa"))
        XCTAssertNotNil(SnapshotStore.save(image(), hostID: "bbb"))
        XCTAssertEqual(storedFiles(), ["aaa.jpg", "bbb.jpg"])

        SnapshotStore.setEnabled(false)
        XCTAssertFalse(SnapshotStore.isEnabled)
        XCTAssertEqual(storedFiles(), [], "existing previews are deleted with the switch")
        XCTAssertNil(SnapshotStore.save(image(), hostID: "aaa"), "nothing is saved while it's off")
        XCTAssertEqual(storedFiles(), [])
        XCTAssertNil(SnapshotStore.load(hostID: "aaa"))
        XCTAssertNil(SnapshotStore.modificationDate(hostID: "aaa"))

        SnapshotStore.setEnabled(true)
        XCTAssertNotNil(SnapshotStore.save(image(), hostID: "aaa"))
        XCTAssertNotNil(SnapshotStore.load(hostID: "aaa"))
    }

    /// A preview that reached the folder while the setting is off (an older build, a
    /// restored cache) is never shown and goes at the next save or prune.
    func testLeftoversAreNeitherShownNorKeptWhileOff() throws {
        XCTAssertNotNil(SnapshotStore.save(image(), hostID: "aaa"))
        XCTAssertNotNil(SnapshotStore.save(image(), hostID: "bbb"))
        SnapshotStore.defaults.set(false, forKey: SnapshotStore.preferenceKey)   // switched off without the cleanup
        XCTAssertNil(SnapshotStore.load(hostID: "aaa"))
        XCTAssertNil(SnapshotStore.save(image(), hostID: "aaa"))
        XCTAssertEqual(storedFiles(), ["bbb.jpg"], "a refused save removes that Mac's old preview")
        SnapshotStore.prune(keeping: ["aaa", "bbb"])
        XCTAssertEqual(storedFiles(), [])
    }

    // MARK: F-34

    func testTheMetricsLogCarriesTheDeviceIDNeverTheName() throws {
        SessionMetricsLog.record("connect", ["host": "Alex's Studio", "host_id": "0123abcd", "force_relay": false])
        SessionMetricsLog.record("failed", ["message": SessionMetricsLog.withoutName("Alex's Studio didn't answer.", of: "Alex's Studio"),
                                            "host_id": "0123abcd"])
        SessionMetricsLog.flush()
        let text = try String(contentsOf: SessionMetricsLog.url, encoding: .utf8)
        XCTAssertFalse(text.contains("Studio"), text)
        XCTAssertFalse(text.contains("\"host\""), text)
        XCTAssertEqual(text.components(separatedBy: "\"host_id\":\"0123abcd\"").count, 3)
        XCTAssertTrue(text.contains("the Mac didn't answer."))
        XCTAssertEqual(SessionMetricsLog.withoutName("Failed.", of: ""), "Failed.")
    }

    private func peer(_ name: String) -> TrustedPeer {
        let id = DeviceIdentity.generate()
        return TrustedPeer(deviceID: id.deviceID, ed25519: id.ed25519Public, x25519: id.x25519Public, name: name, platform: FHPlatform.macos.rawValue)
    }

    func testAMacThatSaysNotPairedIsMarkedAndLosesItsPreview() throws {
        let trust = TrustStore(url: dir.appendingPathComponent("hosts.json"))
        let studio = peer("Studio"), office = peer("Office")
        XCTAssertTrue(trust.add(studio))
        XCTAssertTrue(trust.add(office))
        let directory = ClientDirectory(identity: DeviceIdentity.generate(), trust: trust, deviceName: "Phone")
        XCTAssertNotNil(SnapshotStore.save(image(), hostID: studio.deviceID))
        XCTAssertEqual(directory.hosts.map(\.unpaired), [false, false])

        directory.hostSaidNotPaired("someone-else")
        XCTAssertEqual(directory.hosts.map(\.unpaired), [false, false], "only Macs in the list")
        directory.hostSaidNotPaired(studio.deviceID)
        let row = try XCTUnwrap(directory.hosts.first { $0.id == studio.deviceID })
        XCTAssertTrue(row.unpaired)
        XCTAssertEqual(row.online, false)
        XCTAssertNil(SnapshotStore.load(hostID: studio.deviceID))
        XCTAssertEqual(directory.hosts.first { $0.id == office.deviceID }?.unpaired, false)

        // The signed reject reaches the directory as a notification from the session.
        NotificationCenter.default.post(name: ClientSession.hostSaidNotPaired, object: nil, userInfo: [ClientSession.hostIDKey: office.deviceID])
        let marked = expectation(description: "marked")
        DispatchQueue.main.async { marked.fulfill() }
        wait(for: [marked], timeout: 2)
        XCTAssertEqual(directory.hosts.first { $0.id == office.deviceID }?.unpaired, true)

        XCTAssertTrue(trust.remove(studio.deviceID))   // Forget, without its server call
        XCTAssertEqual(directory.hosts.map(\.id), [office.deviceID])
    }
}
