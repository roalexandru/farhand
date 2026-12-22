// Renders the Android launcher icon layers from the same mark as the Apple icons (scripts/make-icons.swift):
// the teal pointing hand in a ring. Adaptive icons are 108 dp with a 66 dp safe zone, so the ring is drawn at
// 60 dp across. Writes android/app/src/main/res/drawable-<density>/ic_launcher_foreground.png (full colour,
// transparent background) and ic_launcher_monochrome.png (one colour, for themed icons).
// Usage: swift scripts/make-android-icons.swift   (run from the repo root)
import AppKit

let densities: [(String, CGFloat)] = [("mdpi", 1), ("hdpi", 1.5), ("xhdpi", 2), ("xxhdpi", 3), ("xxxhdpi", 4)]
let teal = NSColor(red: 0x2D / 255, green: 0xD4 / 255, blue: 0xBF / 255, alpha: 1)

func render(px: Int, monochrome: Bool) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let color = monochrome ? NSColor.white : teal
    let ringDiameter = s * 60 / 108
    let ringRect = NSRect(x: (s - ringDiameter) / 2, y: (s - ringDiameter) / 2, width: ringDiameter, height: ringDiameter)
    let ring = NSBezierPath(ovalIn: ringRect)
    ring.lineWidth = ringDiameter * 0.053
    color.withAlphaComponent(monochrome ? 0.6 : 0.35).setStroke(); ring.stroke()
    let cfg = NSImage.SymbolConfiguration(pointSize: ringDiameter * 0.636, weight: .semibold).applying(.init(paletteColors: [color]))
    if let sym = NSImage(systemSymbolName: "hand.point.up.left.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let sz = sym.size
        sym.draw(in: NSRect(x: s / 2 - sz.width / 2, y: s / 2 - sz.height / 2, width: sz.width, height: sz.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let res = "android/app/src/main/res"
for (name, scale) in densities {
    let dir = "\(res)/drawable-\(name)"
    try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let px = Int(108 * scale)
    try! render(px: px, monochrome: false).write(to: URL(fileURLWithPath: "\(dir)/ic_launcher_foreground.png"))
    try! render(px: px, monochrome: true).write(to: URL(fileURLWithPath: "\(dir)/ic_launcher_monochrome.png"))
}
print("launcher icon layers written")
