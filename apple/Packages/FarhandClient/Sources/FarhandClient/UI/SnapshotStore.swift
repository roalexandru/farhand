import CoreGraphics
import FarhandCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Keeps the last frame of each host on disk, so the next connect starts with a
/// blurred picture of that screen instead of a blank one.
public enum SnapshotStore {
    static func url(for hostID: String) -> URL {
        let dir = FarhandPaths.supportDirectory.appendingPathComponent("snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(hostID).jpg")
    }

    public static func save(_ image: CGImage, hostID: String) {
        let u = url(for: hostID) as CFURL
        guard let dest = CGImageDestinationCreateWithURL(u, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    public static func load(hostID: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url(for: hostID) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public static func remove(hostID: String) { try? FileManager.default.removeItem(at: url(for: hostID)) }
}
