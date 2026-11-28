import CoreVideo
import Foundation
@preconcurrency import WebRTC
import XCTest
@testable import FarhandCore

final class HEVCCodecTests: XCTestCase {
    func testAnnexBRoundTrip() {
        let units: [Data] = [Data([0x40, 0x01, 0x0C]), Data([0x42, 0x01, 0x00, 0x00, 0x05]), Data([0x26, 0x01, 0xAF])]
        var lengthPrefixed = Data()
        for u in units { var n = UInt32(u.count).bigEndian; lengthPrefixed.append(Data(bytes: &n, count: 4)); lengthPrefixed.append(u) }
        let annexB = AnnexB.fromLengthPrefixed(lengthPrefixed)!
        XCTAssertEqual(AnnexB.split(annexB), units)
        XCTAssertEqual(units.map(AnnexB.hevcType), [32, 33, 19])
        // 3-byte start codes too, and a truncated length is rejected.
        XCTAssertEqual(AnnexB.split(Data([0, 0, 1, 0x40, 0x01, 0, 0, 1, 0x26, 0x01])), [Data([0x40, 0x01]), Data([0x26, 0x01])])
        XCTAssertNil(AnnexB.fromLengthPrefixed(Data([0, 0, 0, 9, 1, 2])))
    }

    func testStillRefineSteps() {
        let p = StillRefinePolicy()
        let fast = 8_000_000, mid = 3_000_000, slow = 1_500_000
        typealias S = StillRefinePolicy
        XCTAssertEqual(S.step(repeats: 0, level: 0, bitrateBps: fast, policy: p), .none)
        XCTAssertEqual(S.step(repeats: 1, level: 0, bitrateBps: fast, policy: p), .none)
        XCTAssertEqual(S.step(repeats: 2, level: 0, bitrateBps: fast, policy: p), .refine(qp: 30))
        XCTAssertEqual(S.step(repeats: 3, level: 1, bitrateBps: fast, policy: p), .refine(qp: 24))
        XCTAssertEqual(S.step(repeats: 4, level: 2, bitrateBps: fast, policy: p), .none)
        XCTAssertEqual(S.step(repeats: 2, level: 0, bitrateBps: mid, policy: p), .refine(qp: 32))
        XCTAssertEqual(S.step(repeats: 3, level: 0, bitrateBps: slow, policy: p), .none)
        XCTAssertEqual(S.step(repeats: 0, level: 2, bitrateBps: fast, policy: p), .restore)
    }

    func testCodecPreferencesDropFECAndRTXOnlyForHEVCSessions() {
        XCTAssertTrue(PeerSession.keep("H265", hevc: true, dropRTX: false))
        XCTAssertFalse(PeerSession.keep("H265", hevc: false, dropRTX: false))
        // Host answering an offer with H.265: no RTX/FEC.
        for name in ["rtx", "red", "ulpfec", "flexfec-03"] {
            XCTAssertFalse(PeerSession.keep(name, hevc: true, dropRTX: true), name)
            // Client offers, and H.264 sessions: unchanged from before HEVC.
            XCTAssertTrue(PeerSession.keep(name, hevc: true, dropRTX: false), name)
            XCTAssertTrue(PeerSession.keep(name, hevc: false, dropRTX: false), name)
        }
        XCTAssertTrue(PeerSession.keep("H264", hevc: true, dropRTX: true))
    }

    /// A screen of thin "text" strokes, NV12.
    static func textScreen(width: Int, height: Int, scroll: Int = 0) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attrs, &pb)
        let p = pb!
        CVPixelBufferLockBaseAddress(p, [])
        let y = CVPixelBufferGetBaseAddressOfPlane(p, 0)!.assumingMemoryBound(to: UInt8.self)
        let ys = CVPixelBufferGetBytesPerRowOfPlane(p, 0)
        var seed: UInt32 = 12345
        func rnd() -> Int { seed = seed &* 1_103_515_245 &+ 12345; return Int(seed >> 16) }
        for r in 0..<height { memset(y + r * ys, 245, width) }
        // Lines of 9 px tall glyphs made of 1-2 px strokes, the page scrolled up by `scroll` px.
        var row = 8 - scroll
        while row < -14 { row += 14; for _ in 0..<(width / 7 * 3 * 3) { _ = rnd() } }
        while row + 12 < height {
            var col = 8
            while col + 8 < width {
                for _ in 0..<3 {
                    let x = col + rnd() % 6, yy = row + rnd() % 9
                    if rnd() % 2 == 0 { for k in 0..<(2 + rnd() % 5) where yy + k < row + 10 && yy + k >= 0 { y[(yy + k) * ys + x] = 20 } }
                    else { let n = 2 + rnd() % 5; if yy >= 0 { for k in 0..<n where x + k < col + 7 { y[yy * ys + x + k] = 20 } } }
                }
                col += 7 + (rnd() % 9 == 0 ? 6 : 0)
            }
            row += 14
        }
        let uv = CVPixelBufferGetBaseAddressOfPlane(p, 1)!
        memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(p, 1) * height / 2)
        CVPixelBufferUnlockBaseAddress(p, [])
        return p
    }

    static func lumaPSNR(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(a), h = CVPixelBufferGetHeight(a)
        let pa = CVPixelBufferGetBaseAddressOfPlane(a, 0)!.assumingMemoryBound(to: UInt8.self)
        let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        let sa = CVPixelBufferGetBytesPerRowOfPlane(a, 0), sb = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        var se = 0.0
        for r in 0..<h { for c in 0..<w { let d = Double(pa[r * sa + c]) - Double(pb[r * sb + c]); se += d * d } }
        let mse = se / Double(w * h)
        return mse == 0 ? 99 : 10 * log10(255 * 255 / mse)
    }

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var encoded: [RTCEncodedImage] = []
        var decoded: [CVPixelBuffer] = []
    }

    /// Scrolls a page of text for `scrollFrames` frames at 30 fps (rate control spends the
    /// bitrate on motion), then holds the last screen still as the capture side does
    /// (a copy every 200 ms). Returns the encoded sizes of the still part and the luma
    /// PSNR of the last decoded frame.
    func scrollThenStill(refine: Bool, kbps: UInt32, scrollFrames: Int = 20, copies: Int = 8) throws -> (stillBytes: [Int], psnr: Double) {
        try XCTSkipUnless(HEVCSupport.encoderAvailable && HEVCSupport.decoderAvailable, "no HEVC hardware")
        let w = 1920, h = 1080
        let screens = (0..<scrollFrames).map { Self.textScreen(width: w, height: h, scroll: $0 * 6) }
        let box = Box()
        let enc = HEVCEncoder()
        if !refine { enc.refinePolicy.afterRepeats = .max }
        enc.setCallback { img, _ in box.lock.withLock { box.encoded.append(img) }; return true }
        let settings = RTCVideoEncoderSettings()
        settings.width = UInt16(w); settings.height = UInt16(h)
        settings.startBitrate = kbps; settings.maxBitrate = kbps; settings.maxFramerate = 30
        settings.mode = .screensharing
        XCTAssertEqual(enc.startEncode(with: settings, numberOfCores: 4), 0)
        var t: Int64 = 0
        func push(_ pb: CVPixelBuffer, gapMs: Int64) {
            let f = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pb), rotation: ._0, timeStampNs: t * 1_000_000)
            f.timeStamp = Int32(truncatingIfNeeded: t * 90)
            XCTAssertEqual(enc.encode(f, codecSpecificInfo: nil, frameTypes: [NSNumber(value: RTCFrameType.videoFrameDelta.rawValue)]), 0)
            t += gapMs
            Thread.sleep(forTimeInterval: Double(gapMs) / 1000)   // real time: the rate control paces on it
        }
        for pb in screens { push(pb, gapMs: 33) }
        Thread.sleep(forTimeInterval: 0.2)
        let movingCount = box.lock.withLock { box.encoded.count }   // frames out during the scroll
        // The same buffer object each time, as ScreenCaptureMedia's repeat timer sends it.
        for _ in 0..<copies { push(screens.last!, gapMs: 200) }
        Thread.sleep(forTimeInterval: 0.3)
        _ = enc.release()
        let encoded = box.lock.withLock { box.encoded }
        let dec = HEVCDecoder()
        dec.setCallback { f in
            if let pb = (f.buffer as? RTCCVPixelBuffer)?.pixelBuffer { box.lock.withLock { box.decoded.append(pb) } }
        }
        for img in encoded { XCTAssertEqual(dec.decode(img, missingFrames: false, codecSpecificInfo: nil, renderTimeMs: 0), 0) }
        let deadline = Date().addingTimeInterval(3)
        while box.lock.withLock({ box.decoded.count }) < encoded.count, Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        _ = dec.release()
        let decoded = box.lock.withLock { box.decoded }
        let last = try XCTUnwrap(decoded.last)
        let psnr = Self.lumaPSNR(screens.last!, last)
        let still = Array(encoded.dropFirst(movingCount).map(\.buffer.count))
        print("METRIC hevc_still kbps=\(kbps) refine=\(refine) psnr_still=\(String(format: "%.1f", psnr)) still_bytes=\(still)")
        return (still, psnr)
    }

    /// After scrolling, a still screen ends up sharper with refinement than with rate
    /// control alone. (The worst case: every row of a 1080p screen is dense text. The
    /// refined frame's size is printed as evidence; real screens are mostly empty.)
    func testStillScreenRefinementSharpensText() throws {
        for kbps: UInt32 in [8000, 3000] {
            let plain = try scrollThenStill(refine: false, kbps: kbps)
            let refined = try scrollThenStill(refine: true, kbps: kbps)
            XCTAssertGreaterThanOrEqual(refined.psnr, plain.psnr + 3, "refinement should add at least 3 dB at \(kbps) kbps")
        }
    }
}

/// What a real negotiation ends up with: RTX/FEC only left out when the session is HEVC.
final class CodecNegotiationTests: LoopbackHarness {
    private func answer(hevcSetting: Bool) throws -> String {
        let key = HEVCSupport.preferenceKey
        let old = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(hevcSetting, forKey: key)
        defer { UserDefaults.standard.set(old, forKey: key) }
        let rig = makeRig()
        Thread.sleep(forTimeInterval: 0.2)
        rig.client.connect()
        waitUntil(5, "live") { rig.clientRec.phase == .live && rig.clientRec.channelsAreOpen }
        let sdp = try XCTUnwrap(rig.host.answerSDPForTests)
        rig.client.end()
        return sdp
    }

    private func codecs(_ sdp: String) -> Set<String> {
        Set(sdp.split(separator: "\r\n").compactMap { line -> String? in
            guard line.hasPrefix("a=rtpmap:"), let name = line.split(separator: " ").last?.split(separator: "/").first else { return nil }
            return name.lowercased()
        })
    }

    func testH264SessionKeepsRTXAsBefore() throws {
        let c = codecs(try answer(hevcSetting: false))
        XCTAssertTrue(c.contains("h264"), "\(c)")
        XCTAssertFalse(c.contains("h265"), "\(c)")
        XCTAssertTrue(c.contains("rtx"), "\(c)")
    }

    func testHEVCSessionLeavesOutRTXAndFEC() throws {
        try XCTSkipUnless(HEVCSupport.decoderAvailable && HEVCSupport.encoderAvailable, "no hardware HEVC")
        let c = codecs(try answer(hevcSetting: true))
        XCTAssertTrue(c.contains("h265"), "\(c)")
        XCTAssertTrue(c.isDisjoint(with: ["rtx", "red", "ulpfec", "flexfec-03"]), "\(c)")
    }
}
