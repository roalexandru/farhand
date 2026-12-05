import AppKit
import FarhandCore
import Foundation
import os

/// Texts for file transfer on the Mac (README §6, Files). The setting itself is
/// `HostSetting.fileTransfer`.
public enum FileTransferDefaults {
    public static let disabledReason = "File transfer is turned off on this Mac (Farhand Settings)."
}

/// HostFileProvider for the Mac: received files go to ~/Downloads, "Get from Mac" sends
/// what is copied on the general pasteboard, and a client's clipboard image lands there.
public final class HostFiles: HostFileProvider, @unchecked Sendable {
    /// Progress and results, on the host's session queue.
    public var onEvent: ((FileTransferEvent) -> Void)?
    /// The "Allow file transfer" setting, read for every offer and request.
    public var isAllowed: () -> Bool
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "files")

    public init(isAllowed: @escaping () -> Bool = { true }) {
        self.isAllowed = isAllowed
    }

    public func filesBlockedReason() -> String? {
        isAllowed() ? nil : FileTransferDefaults.disabledReason
    }

    public func incomingDirectory() -> URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    public func copiedItems() -> HostCopiedItems {
        Self.items(on: .general)
    }

    /// Files beat images beat text, as Finder puts several representations on the pasteboard.
    /// An image or text that a password manager or clipboard tool marked concealed,
    /// transient or auto-generated (nspasteboard.org) is never handed out, exactly as the
    /// shared clipboard never sends it (`HostClipboard.sharableText`): to a client it
    /// reads as nothing copied (S1).
    static func items(on pb: NSPasteboard) -> HostCopiedItems {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        guard Set((pb.types ?? []).map(\.rawValue)).isDisjoint(with: HostClipboard.privateTypes) else { return .nothing }
        if let png = pb.data(forType: .png) { return .image(png, mimeType: "image/png") }
        if let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return .image(png, mimeType: "image/png")
        }
        if let text = pb.string(forType: .string), !text.isEmpty { return .text(text) }
        return .nothing
    }

    public func setClipboard(data: Data, mimeType: String) {
        let type: NSPasteboard.PasteboardType
        switch mimeType {
        case "image/png": type = .png
        case "image/tiff": type = .tiff
        default:
            // Anything else an image decoder understands is stored as PNG.
            guard let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) else {
                log.error("clipboard data of type \(mimeType, privacy: .public) isn't an image; ignored")
                return
            }
            return setClipboard(data: png, mimeType: "image/png")
        }
        DispatchQueue.main.async {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(data, forType: type)
            HostClipboard.noteOwnWrite(pb)
        }
    }

    public func fileEvent(_ event: FileTransferEvent) {
        if case .receivedFile(let url, _, _, _) = event {
            // Makes the Downloads stack in the Dock bounce, as a browser download does.
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: url.path)
        }
        onEvent?(event)
    }
}
