import CoreVideo
import XCTest
@preconcurrency import WebRTC
@testable import FarhandClient

final class RendererTests: XCTestCase {
    /// Solid NV12 frame (full range) with the given Y/Cb/Cr.
    func nv12(_ w: Int, _ h: Int, y: UInt8, cb: UInt8, cr: UInt8) -> RTCVideoFrame {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attrs, &pb)
        let b = pb!
        CVPixelBufferLockBaseAddress(b, [])
        let yp = CVPixelBufferGetBaseAddressOfPlane(b, 0)!
        memset(yp, Int32(y), CVPixelBufferGetBytesPerRowOfPlane(b, 0) * h)
        let uv = CVPixelBufferGetBaseAddressOfPlane(b, 1)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(b, 1)
        for row in 0..<(h / 2) { for col in 0..<(w / 2) { uv[row * stride + col * 2] = cb; uv[row * stride + col * 2 + 1] = cr } }
        CVPixelBufferUnlockBaseAddress(b, [])
        return RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: b), rotation: ._0, timeStampNs: 0)
    }

    @MainActor
    func testShadersCompileAndConvertColor() throws {
        let v = FarhandVideoView()
        try XCTSkipIf(v.device == nil, "no Metal device")
        XCTAssertTrue(v.pipelinesReady)
        // BT.709 full-range teal-ish: Y=150, Cb=150, Cr=60 → R low, G high, B high.
        v.renderFrame(nv12(64, 64, y: 150, cb: 150, cr: 60))
        let px = try XCTUnwrap(v.renderOffscreen(width: 64, height: 64))
        let i = (32 * 64 + 32) * 4
        let (b, g, r) = (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
        // Expected: R = 150 + 1.5748*(60-128) ≈ 43; G ≈ 150 - 0.1873*22 - 0.4681*(-68) ≈ 178; B ≈ 150 + 1.8556*22 ≈ 191
        XCTAssertEqual(r, 43, accuracy: 3); XCTAssertEqual(g, 178, accuracy: 3); XCTAssertEqual(b, 191, accuracy: 3)
    }

    @MainActor
    func testLetterboxKeepsBackground() throws {
        let v = FarhandVideoView()
        try XCTSkipIf(v.device == nil, "no Metal device")
        v.renderFrame(nv12(64, 32, y: 255, cb: 128, cr: 128)) // white 2:1 frame
        var vp = Viewport()
        vp.viewSize = CGSize(width: 64, height: 64)
        vp.remoteSize = CGSize(width: 64, height: 32)
        v.setTransform(vp.ndcTransform)
        let px = try XCTUnwrap(v.renderOffscreen(width: 64, height: 64))
        func pixel(_ x: Int, _ y: Int) -> Int { Int(px[(y * 64 + x) * 4 + 2]) }
        XCTAssertGreaterThan(pixel(32, 32), 240, "center is the white frame")
        XCTAssertLessThan(pixel(32, 2), 20, "top letterbox shows the dark background")
    }
}
