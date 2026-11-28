import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// This device's clipboard, for "Send clipboard" and "Get from Mac".
public enum LocalPasteboard {
    public enum Content: Equatable {
        case image(Data, mimeType: String)
        case text(String)
        case nothing
    }

    /// What is copied here: an image beats text (a copied photo often carries a caption).
    @MainActor public static func read() -> Content {
        #if canImport(UIKit)
        let pb = UIPasteboard.general
        if pb.hasImages, let img = pb.image, let png = img.pngData() { return .image(png, mimeType: "image/png") }
        if let s = pb.string, !s.isEmpty { return .text(s) }
        return .nothing
        #else
        let pb = NSPasteboard.general
        if pb.string(forType: .string) == nil {
            if let png = pb.data(forType: .png) { return .image(png, mimeType: "image/png") }
            if let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) { return .image(png, mimeType: "image/png") }
        }
        if let s = pb.string(forType: .string), !s.isEmpty { return .text(s) }
        return .nothing
        #endif
    }

    @MainActor public static func write(text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    /// Returns false if `data` isn't an image this device can show.
    @MainActor @discardableResult public static func write(image data: Data) -> Bool {
        #if canImport(UIKit)
        guard let img = UIImage(data: data) else { return false }
        UIPasteboard.general.image = img
        return true
        #else
        guard NSImage(data: data) != nil else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? .png : .tiff)
        return true
        #endif
    }
}
