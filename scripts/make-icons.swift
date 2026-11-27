// Renders the placeholder Farhand app icon and asset catalogs.
// Usage: swift scripts/make-icons.swift   (run from the repo root)
import AppKit

func render(_ px: Int, rounded: Bool) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let bg = NSColor(red: 0x16 / 255, green: 0x19 / 255, blue: 0x1E / 255, alpha: 1)
    let inset = rounded ? s * 0.1 : 0
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = rounded ? NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225) : NSBezierPath(rect: rect)
    bg.setFill(); path.fill()
    // Teal glow ring.
    let teal = NSColor(red: 0x2D / 255, green: 0xD4 / 255, blue: 0xBF / 255, alpha: 1)
    let ring = NSBezierPath(ovalIn: rect.insetBy(dx: rect.width * 0.17, dy: rect.width * 0.17))
    ring.lineWidth = rect.width * 0.035
    teal.withAlphaComponent(0.35).setStroke(); ring.stroke()
    let cfg = NSImage.SymbolConfiguration(pointSize: rect.width * 0.42, weight: .semibold).applying(.init(paletteColors: [teal]))
    if let sym = NSImage(systemSymbolName: "hand.point.up.left.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let sz = sym.size
        sym.draw(in: NSRect(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2, width: sz.width, height: sz.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
func write(_ dir: String, _ name: String, _ data: Data) {
    try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try! data.write(to: URL(fileURLWithPath: "\(dir)/\(name)"))
}
func json(_ dir: String, _ obj: Any) {
    let d = try! JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
    write(dir, "Contents.json", d)
}

let info = ["author": "xcode", "version": 1] as [String: Any]

// macOS
let mac = "apple/Apps/Mac/Resources/Assets.xcassets"
json(mac, ["info": info])
var macImages: [[String: String]] = []
for (pt, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for sc in scales {
        let name = "icon_\(pt)x\(pt)@\(sc)x.png"
        write("\(mac)/AppIcon.appiconset", name, render(pt * sc, rounded: true))
        macImages.append(["filename": name, "idiom": "mac", "scale": "\(sc)x", "size": "\(pt)x\(pt)"])
    }
}
json("\(mac)/AppIcon.appiconset", ["images": macImages, "info": info])

// iOS (single-size icon; the system applies the mask)
let ios = "apple/Apps/iOS/Resources/Assets.xcassets"
json(ios, ["info": info])
write("\(ios)/AppIcon.appiconset", "icon-1024.png", render(1024, rounded: false))
json("\(ios)/AppIcon.appiconset", ["images": [["filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]], "info": info])
json("\(ios)/LaunchBackground.colorset", ["colors": [["idiom": "universal", "color": ["color-space": "srgb",
    "components": ["red": "0x0B", "green": "0x0D", "blue": "0x10", "alpha": "1.000"]]]], "info": info])
json("\(ios)/AccentColor.colorset", ["colors": [["idiom": "universal", "color": ["color-space": "srgb",
    "components": ["red": "0x2D", "green": "0xD4", "blue": "0xBF", "alpha": "1.000"]]]], "info": info])
json("\(mac)/AccentColor.colorset", ["colors": [["idiom": "universal", "color": ["color-space": "srgb",
    "components": ["red": "0x2D", "green": "0xD4", "blue": "0xBF", "alpha": "1.000"]]]], "info": info])
print("icons written")
