import CoreVideo
import Foundation

/// Zoom detail (README §6): a frame of an area (SetViewport) ends with a 16-row strip
/// whose marker names the area's generation, so the client draws each frame where it
/// belongs even while the host switches areas. 20 cells, 32 px wide from x = 0: sync
/// 1,0,1,0, the generation's 8 bits (most significant first), the same bits inverted.
/// 1 = white, 0 = black. The strip is never shown.
public enum ViewportMarker {
    public static let stripRows = 16
    public static let cellWidth = 32
    public static let cellCount = 20
    static let sync: [Bool] = [true, false, true, false]
    /// Narrowest frame that can carry a marker.
    public static var minWidth: Int { cellWidth * cellCount }

    /// The cells for `generation` (1...255).
    public static func cells(for generation: UInt8) -> [Bool] {
        precondition(generation != 0, "generation 0 is the whole display, never marked")
        let bits = (0..<8).map { generation & (0x80 >> $0) != 0 }
        return sync + bits + bits.map { !$0 }
    }

    /// The generation the cells name, or nil if they aren't a marker.
    public static func read(_ cells: [Bool]) -> UInt8? {
        guard cells.count == cellCount, Array(cells[0..<4]) == sync else { return nil }
        var g: UInt8 = 0
        for i in 0..<8 {
            guard cells[4 + i] != cells[12 + i] else { return nil }
            g = g << 1 | (cells[4 + i] ? 1 : 0)
        }
        return g == 0 ? nil : g
    }

    /// Reads the marker from 8-bit luma rows (NV12 plane 0 or I420 Y): the cell centres
    /// of the strip's middle row. nil when the frame is too small or carries none.
    public static func read(luma: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int) -> UInt8? {
        guard width >= minWidth, height > stripRows, stride >= width else { return nil }
        let row = luma + (height - stripRows / 2) * stride
        // Two samples per cell, both must agree: a smeared edge never reads as a bit.
        var cells: [Bool] = []
        cells.reserveCapacity(cellCount)
        for i in 0..<cellCount {
            let a = row[i * cellWidth + cellWidth / 2 - 4], b = row[i * cellWidth + cellWidth / 2 + 4]
            let ha = a >= 128, hb = b >= 128
            guard ha == hb else { return nil }
            cells.append(ha)
        }
        return read(cells)
    }

    /// Reads the marker from a biplanar (NV12) or single-plane 8-bit buffer.
    public static func read(_ pb: CVPixelBuffer) -> UInt8? {
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pb)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb) else { return nil }
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        let w = planar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb)
        let h = planar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb)
        return read(luma: base.assumingMemoryBound(to: UInt8.self), stride: stride, width: w, height: h)
    }

    /// Writes the marker for `generation` into the last `stripRows` rows of a biplanar
    /// 4:2:0 buffer (luma white/black, chroma neutral). False if it can't.
    @discardableResult
    public static func write(_ generation: UInt8, into pb: CVPixelBuffer) -> Bool {
        guard CVPixelBufferIsPlanar(pb), CVPixelBufferGetPlaneCount(pb) == 2,
              CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        guard w >= minWidth, h > stripRows, let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return false }
        let fullRange = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let (white, black): (UInt8, UInt8) = fullRange ? (255, 0) : (235, 16)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), uvStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let cells = cells(for: generation)
        let yp = y.assumingMemoryBound(to: UInt8.self)
        for r in (h - stripRows)..<h {
            let row = yp + r * yStride
            for (i, on) in cells.enumerated() { memset(row + i * cellWidth, Int32(on ? white : black), cellWidth) }
        }
        let uvp = uv.assumingMemoryBound(to: UInt8.self)
        for r in (h - stripRows) / 2..<(h + 1) / 2 { memset(uvp + r * uvStride, 128, min(uvStride, cellWidth * cellCount)) }
        return true
    }
}

public extension Channel {
    /// Zoom detail: stream `rect` (normalized to the display) at `size` pixels, as
    /// `generation` (1...255).
    static func viewport(generation: UInt8, rect: CGRect, size: (width: Int, height: Int)) -> FHChannelMessage {
        var v = FHSetViewport()
        v.generation = UInt32(generation)
        v.x = Float(rect.minX); v.y = Float(rect.minY)
        v.width = Float(rect.width); v.height = Float(rect.height)
        v.widthPx = UInt32(max(0, size.width)); v.heightPx = UInt32(max(0, size.height))
        var c = FHChannelMessage()
        c.setViewport = v
        return c
    }

    /// Zoom detail off: the whole display again.
    static var wholeDisplay: FHChannelMessage {
        var c = FHChannelMessage()
        c.setViewport = FHSetViewport()
        return c
    }
}

/// Checks shared by both ends of zoom detail.
public enum ViewportGeometry {
    /// Smallest area side a client may ask for (normalized): deeper zoom than this gains
    /// nothing a 4K-wide stream doesn't already show.
    public static let minSide: Float = 0.02

    /// A normalized area inside the display, not degenerate.
    public static func isValidArea(x: Float, y: Float, width: Float, height: Float) -> Bool {
        guard [x, y, width, height].allSatisfy(\.isFinite), x >= 0, y >= 0,
              width >= minSide, height >= minSide, width <= 1, height <= 1 else { return false }
        return x + width <= 1.0001 && y + height <= 1.0001
    }
}
