import CoreGraphics
import CoreImage
import FarhandCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Keeps a small, blurred picture of each host's last frame, so the next connect and
/// the home-screen card show a hint of that screen instead of a blank one.
///
/// Remote screens can show anything (passwords, mail), so the stored image is never
/// the sharp frame (security review F-12): it is downscaled and blurred before it
/// touches disk, lives in Caches (not backed up, and excluded from backup explicitly),
/// is written with complete file protection on iOS, and is deleted when the host is
/// forgotten, revoked or no longer paired.
public enum SnapshotStore {
    /// Longest edge of the stored image, in pixels. Enough for a card, useless for reading text.
    static let maxStoredWidth: CGFloat = 320
    /// Gaussian blur radius applied after downscaling, in stored pixels.
    static let blurRadius: Double = 6

    /// Caches: never in iCloud or Finder backups, and the system may purge it.
    static let defaultDirectory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("Farhand/snapshots", isDirectory: true)
    }()

    /// Overridable for tests.
    nonisolated(unsafe) static var directory: URL = defaultDirectory
    nonisolated(unsafe) static var defaults: UserDefaults = .standard

    /// "Show previews of your Macs" (client setting, default on; F-12). Off: nothing is
    /// saved, nothing is shown, and what was stored is deleted.
    public static let preferenceKey = "client.showPreviews"

    public static var isEnabled: Bool { defaults.object(forKey: preferenceKey) as? Bool ?? true }

    /// Saves the setting; turning it off deletes every stored snapshot at once.
    public static func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: preferenceKey)
        if !on { removeAll() }
    }

    /// Deletes every stored snapshot.
    public static func removeAll() {
        removeLegacy()
        try? FileManager.default.removeItem(at: directory)
    }

    static func url(for hostID: String) -> URL? {
        // Host IDs are hex/base32 device IDs; refuse anything that could escape the directory.
        guard !hostID.isEmpty, hostID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return directory.appendingPathComponent("\(hostID).jpg")
    }

    /// Downscales and blurs `image`, stores it, and returns what was stored (nil on failure).
    @discardableResult
    public static func save(_ image: CGImage, hostID: String) -> CGImage? {
        removeLegacy()
        guard isEnabled else { remove(hostID: hostID); return nil }
        guard let u = url(for: hostID), let safe = obscured(image), let data = jpegData(safe) else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            try data.write(to: u, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: u, options: .atomic)
            #endif
            var file = u
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try file.setResourceValues(values)
            return safe
        } catch {
            try? FileManager.default.removeItem(at: u)
            return nil
        }
    }

    public static func load(hostID: String) -> CGImage? {
        guard isEnabled, let u = url(for: hostID), let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// When the stored snapshot was written, or nil if there is none.
    public static func modificationDate(hostID: String) -> Date? {
        guard isEnabled, let u = url(for: hostID) else { return nil }
        return (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    public static func remove(hostID: String) {
        guard let u = url(for: hostID) else { return }
        try? FileManager.default.removeItem(at: u)
    }

    /// Deletes every stored snapshot whose host isn't in `hostIDs` (forgotten or revoked hosts).
    public static func prune(keeping hostIDs: Set<String>) {
        // The setting is off (perhaps switched off by an older build's leftover or by
        // hand): nothing stays on disk.
        guard isEnabled else { return removeAll() }
        removeLegacy()
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension == "jpg" && !hostIDs.contains(f.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// Downscale first (cheap, and destroys fine text), then blur. The blur is clamped at
    /// the edges and cropped back so the borders don't fade to transparent.
    static func obscured(_ image: CGImage) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        let input = CIImage(cgImage: image)
        let s = min(1, maxStoredWidth / CGFloat(max(image.width, image.height)))
        let small = input.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let extent = small.extent.integral
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return nil }
        blur.setValue(small.clampedToExtent(), forKey: kCIInputImageKey)
        blur.setValue(blurRadius, forKey: kCIInputRadiusKey)
        guard let out = blur.outputImage?.cropped(to: extent) else { return nil }
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(out, from: extent)
    }

    static func jpegData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Earlier builds kept sharp 1280 px JPEGs in Application Support (backed up). Delete
    /// them; once gone this is a single failed lookup, so it's simply called on every write.
    static func removeLegacy() {
        let old = FarhandPaths.supportDirectory.appendingPathComponent("snapshots", isDirectory: true)
        try? FileManager.default.removeItem(at: old)
    }
}
