import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A file picked in Photos, dropped onto the session (iPad) or chosen in Files, copied
/// into a private temporary folder so it can be read after the picker is gone.
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            PickedFile(url: try copyToOutbox(received.file))
        }
    }

    /// A fresh temporary folder per file keeps the original name without clashes.
    static func copyToOutbox(_ source: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Outgoing/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: dest)
        return dest
    }

    /// Files chosen in the Files app are security-scoped: copy them while access is granted.
    static func importScoped(_ urls: [URL]) async -> [URL] {
        await Task.detached(priority: .userInitiated) {
            urls.compactMap { url -> URL? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? copyToOutbox(url)
            }
        }.value
    }

    /// Deletes copies of files already sent (the next session starts clean).
    static func clearOutbox() {
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("Outgoing", isDirectory: true))
    }
}

enum ReceivedFiles {
    /// Documents, shown in Files › On My iPhone › Farhand (UIFileSharingEnabled).
    static var directory: URL? { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first }
}
