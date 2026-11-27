import CoreGraphics
import FarhandCore
import Foundation
import XCTest
@testable import FarhandClient

/// Remote-screen snapshots at rest (security review F-12).
final class SnapshotStoreTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("snapshots-\(UUID().uuidString)", isDirectory: true)
        SnapshotStore.directory = dir
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    /// A 1280x800 image with sharp 1-pixel black/white stripes (stand-in for text).
    private func stripes(width: Int = 1280, height: Int = 800) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for x in stride(from: 0, to: width, by: 2) { ctx.fill(CGRect(x: x, y: 0, width: 1, height: height)) }
        return ctx.makeImage()!
    }

    /// Max minus min luma over a row of an image.
    private func contrast(_ image: CGImage) -> Int {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let row = (h / 2) * w * 4
        let values = stride(from: w / 4, to: 3 * w / 4, by: 1).map { Int(px[row + $0 * 4]) }
        return values.max()! - values.min()!
    }

    func testStoredImageIsDownscaledAndBlurred() throws {
        let src = stripes()
        XCTAssertGreaterThan(contrast(src), 200)
        let stored = try XCTUnwrap(SnapshotStore.save(src, hostID: "abc123"))
        XCTAssertLessThanOrEqual(CGFloat(max(stored.width, stored.height)), SnapshotStore.maxStoredWidth)
        let loaded = try XCTUnwrap(SnapshotStore.load(hostID: "abc123"))
        XCTAssertEqual(loaded.width, stored.width)
        XCTAssertLessThan(contrast(loaded), 40, "fine detail must not survive on disk")
    }

    func testFileIsExcludedFromBackupAndOutsideApplicationSupport() throws {
        _ = SnapshotStore.save(stripes(width: 64, height: 40), hostID: "abc123")
        let u = try XCTUnwrap(SnapshotStore.url(for: "abc123"))
        let values = try u.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testDefaultDirectoryIsCaches() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        XCTAssertTrue(SnapshotStore.defaultDirectory.path.hasPrefix(caches.path))
        XCTAssertFalse(SnapshotStore.defaultDirectory.path.contains("Application Support"))
    }

    func testRemoveAndPrune() {
        let img = stripes(width: 64, height: 40)
        SnapshotStore.save(img, hostID: "keep")
        SnapshotStore.save(img, hostID: "gone")
        SnapshotStore.save(img, hostID: "removed")
        SnapshotStore.remove(hostID: "removed")
        XCTAssertNil(SnapshotStore.load(hostID: "removed"))
        SnapshotStore.prune(keeping: ["keep"])
        XCTAssertNotNil(SnapshotStore.load(hostID: "keep"))
        XCTAssertNil(SnapshotStore.load(hostID: "gone"), "forgotten or revoked host loses its snapshot")
    }

    func testHostIDCannotEscapeDirectory() {
        XCTAssertNil(SnapshotStore.url(for: "../x"))
        XCTAssertNil(SnapshotStore.url(for: ""))
        XCTAssertNil(SnapshotStore.save(stripes(width: 8, height: 8), hostID: "a/b"))
    }

    func testUnlistedHostsAreReportedForCleanup() throws {
        let list = try JSONDecoder().decode([RemoteHost].self, from: Data(
            #"[{"device_id":"a","name":"A","platform":"PLATFORM_MACOS","online":true,"last_seen_ms":0,"ed25519_public":""}]"#.utf8))
        XCTAssertEqual(ClientDirectory.unlisted(list, pairedIDs: ["a", "b"]), ["b"])
    }
}
