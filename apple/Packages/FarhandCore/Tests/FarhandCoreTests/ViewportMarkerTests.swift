import CoreVideo
import XCTest
@testable import FarhandCore

final class ViewportMarkerTests: XCTestCase {
    private func buffer(_ w: Int, _ h: Int, _ format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, luma: UInt8 = 90) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, format, nil, &pb)
        let b = pb!
        CVPixelBufferLockBaseAddress(b, [])
        memset(CVPixelBufferGetBaseAddressOfPlane(b, 0), Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(b, 0) * h)
        memset(CVPixelBufferGetBaseAddressOfPlane(b, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(b, 1) * h / 2)
        CVPixelBufferUnlockBaseAddress(b, [])
        return b
    }

    func testRoundTripBothRanges() {
        for format in [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] {
            for g: UInt8 in [1, 2, 85, 170, 254, 255] {
                let pb = buffer(1280, 736, format)
                XCTAssertNil(ViewportMarker.read(pb), "a plain frame has no marker")
                XCTAssertTrue(ViewportMarker.write(g, into: pb))
                XCTAssertEqual(ViewportMarker.read(pb), g)
            }
        }
    }

    /// Only the strip is touched: the area's own rows stay as they were.
    func testWritesOnlyTheStrip() {
        let pb = buffer(1280, 736, luma: 77)
        ViewportMarker.write(200, into: pb)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let above = (0..<(736 - ViewportMarker.stripRows)).allSatisfy { r in (0..<1280).allSatisfy { y[r * stride + $0] == 77 } }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        XCTAssertTrue(above)
    }

    /// Compression noise and a blurred cell edge still read right (or not at all).
    func testReadsThroughNoise() {
        var rng = SystemRandomNumberGenerator()
        let w = 1280, h = 720, stride = w
        var luma = [UInt8](repeating: 0, count: stride * h)
        for (i, on) in ViewportMarker.cells(for: 0xA7).enumerated() {
            for r in (h - ViewportMarker.stripRows)..<h {
                for x in (i * 32)..<(i * 32 + 32) { luma[r * stride + x] = on ? 235 : 16 }
            }
        }
        for _ in 0..<50 {
            var noisy = luma
            for k in ((h - ViewportMarker.stripRows) * stride)..<noisy.count { noisy[k] = UInt8(clamping: Int(noisy[k]) + Int.random(in: -40...40, using: &rng)) }
            XCTAssertEqual(noisy.withUnsafeBufferPointer { ViewportMarker.read(luma: $0.baseAddress!, stride: stride, width: w, height: h) }, 0xA7)
        }
        // A flipped bit fails the inverted copy: no marker, never another generation.
        var broken = luma
        for r in (h - ViewportMarker.stripRows)..<h { for x in (5 * 32)..<(6 * 32) { broken[r * stride + x] = 235 - broken[r * stride + x] + 16 } }
        XCTAssertNil(broken.withUnsafeBufferPointer { ViewportMarker.read(luma: $0.baseAddress!, stride: stride, width: w, height: h) })
    }

    func testTooSmallForAMarker() {
        let pb = buffer(320, 240)
        XCTAssertFalse(ViewportMarker.write(3, into: pb))
        XCTAssertNil(ViewportMarker.read(pb))
    }

    func testValidatorChecksSetViewport() {
        func v(_ g: UInt32, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ wp: UInt32 = 1280, _ hp: UInt32 = 720) -> FHChannelMessage {
            var s = FHSetViewport(); s.generation = g; s.x = x; s.y = y; s.width = w; s.height = h; s.widthPx = wp; s.heightPx = hp
            var m = FHChannelMessage(); m.setViewport = s; return m
        }
        XCTAssertNotNil(ChannelValidator.validate(v(1, 0.25, 0.25, 0.5, 0.5)))
        XCTAssertNotNil(ChannelValidator.validate(v(255, 0, 0, 1, 1)))
        XCTAssertNil(ChannelValidator.validate(v(256, 0, 0, 0.5, 0.5)), "generation over 255")
        XCTAssertNil(ChannelValidator.validate(v(1, .nan, 0, 0.5, 0.5)))
        XCTAssertNil(ChannelValidator.validate(v(1, 0.6, 0, 0.5, 0.5)), "past the right edge")
        XCTAssertNil(ChannelValidator.validate(v(1, -0.1, 0, 0.5, 0.5)))
        XCTAssertNil(ChannelValidator.validate(v(1, 0, 0, 0.001, 0.5)), "degenerate")
        XCTAssertNil(ChannelValidator.validate(v(1, 0, 0, 0.5, 0.5, 20_000)), "absurd size")
        // Generation 0 is always fine, and comes out with nothing else set.
        let whole = ChannelValidator.validate(v(0, .nan, 9, 9, 9))
        XCTAssertEqual(whole?.setViewport, FHSetViewport())
    }
}
