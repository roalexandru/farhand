import AppKit
import FarhandCore
import XCTest
@testable import FarhandHost

final class DisplayTargetTests: XCTestCase {
    func testPickedDisplayWinsWhileConnected() {
        XCTAssertEqual(ScreenCaptureMedia.target(preferred: nil, active: [1, 2], main: 1), 1)
        XCTAssertEqual(ScreenCaptureMedia.target(preferred: 2, active: [1, 2], main: 1), 2)
        // Unplugged: back to the main display.
        XCTAssertEqual(ScreenCaptureMedia.target(preferred: 2, active: [1], main: 1), 1)
    }

    func testDisplayListHasTheMainDisplayFirst() throws {
        let list = try XCTUnwrap(ScreenCaptureMedia().displayList())
        try XCTSkipIf(list.displays.isEmpty, "no display connected")
        XCTAssertTrue(list.displays[0].isMain)
        XCTAssertEqual(list.displays.filter(\.isMain).count, 1)
        XCTAssertTrue(list.displays.contains { $0.displayID == list.currentDisplayID })
        XCTAssertTrue(list.displays.allSatisfy { $0.widthPt > 0 && $0.heightPt > 0 })
    }
}

final class HostFilesTests: XCTestCase {
    func pasteboard() -> NSPasteboard { NSPasteboard(name: .init("farhand-test-\(UUID().uuidString)")) }

    func testCopiedFilesWinOverText() throws {
        let pb = pasteboard()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("copied-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: url)
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        guard case .files(let urls) = HostFiles.items(on: pb) else { return XCTFail("expected files") }
        XCTAssertEqual(urls.map(\.standardizedFileURL), [url.standardizedFileURL])
    }

    func testImageAndText() throws {
        let pb = pasteboard()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        pb.clearContents()
        pb.setData(rep.tiffRepresentation!, forType: .tiff)
        guard case .image(let png, "image/png") = HostFiles.items(on: pb) else { return XCTFail("expected an image") }
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        pb.clearContents()
        pb.setString("hi", forType: .string)
        guard case .text("hi") = HostFiles.items(on: pb) else { return XCTFail("expected text") }
        pb.clearContents()
        guard case .nothing = HostFiles.items(on: pb) else { return XCTFail("expected nothing") }
    }

    func testSettingBlocksTransfers() {
        var allowed = false
        let files = HostFiles(isAllowed: { allowed })
        XCTAssertEqual(files.filesBlockedReason(), FileTransferDefaults.disabledReason)
        allowed = true
        XCTAssertNil(files.filesBlockedReason())
    }

    /// S7: a default written by another process doesn't move the gate.
    func testADefaultsWriteNoLongerOpensTheGate() {
        let files = HostFiles(isAllowed: { false })
        UserDefaults.standard.set(true, forKey: HostSetting.fileTransfer.legacyDefaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: HostSetting.fileTransfer.legacyDefaultsKey) }
        XCTAssertEqual(files.filesBlockedReason(), FileTransferDefaults.disabledReason)
    }
}
