import CoreVideo
import XCTest
@preconcurrency import WebRTC
@testable import FarhandCore

/// After a network switch the client asks for a keyframe and the host sends one at once
/// (2026-11-28: Wi-Fi → 5G recovery took 6.9–9 s because the host ignored the request).
final class KeyframeOnRequestTests: XCTestCase {
    final class FakeEncoder: NSObject, RTCVideoEncoder {
        var types: [[NSNumber]] = []
        func encode(_ frame: RTCVideoFrame, codecSpecificInfo info: (any RTCCodecSpecificInfo)?, frameTypes: [NSNumber]) -> Int {
            types.append(frameTypes); return 0
        }
        func setCallback(_ callback: RTCVideoEncoderCallback?) {}
        func startEncode(with settings: RTCVideoEncoderSettings, numberOfCores: Int32) -> Int { 0 }
        func release() -> Int { 0 }
        func setBitrate(_ bitrateKbit: UInt32, framerate: UInt32) -> Int32 { 0 }
        func implementationName() -> String { "fake" }
        func scalingSettings() -> RTCVideoEncoderQpThresholds? { nil }
        var resolutionAlignment: Int { 1 }
        var applyAlignmentToAllSimulcastLayers: Bool { false }
        var supportsNativeHandle: Bool { true }
    }

    static let delta = NSNumber(value: RTCFrameType.videoFrameDelta.rawValue)
    static let key = NSNumber(value: RTCFrameType.videoFrameKey.rawValue)

    static func frame(_ ts: Int64 = 0) -> RTCVideoFrame {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        return RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pb!), rotation: ._0, timeStampNs: ts)
    }

    func testOnlyTheFrameAfterARequestIsForcedToKey() {
        let fake = FakeEncoder()
        let enc = KeyframeOnRequestEncoder(base: fake)
        _ = enc.encode(Self.frame(), codecSpecificInfo: nil, frameTypes: [Self.delta])
        KeyframeRequests.request()
        _ = enc.encode(Self.frame(), codecSpecificInfo: nil, frameTypes: [Self.delta])
        _ = enc.encode(Self.frame(), codecSpecificInfo: nil, frameTypes: [Self.delta])
        XCTAssertEqual(fake.types, [[Self.delta], [Self.key], [Self.delta]])
    }

    func testSeveralRequestsBeforeAFrameGiveOneKeyframe() {
        let fake = FakeEncoder()
        let enc = KeyframeOnRequestEncoder(base: fake)
        KeyframeRequests.request(); KeyframeRequests.request()
        _ = enc.encode(Self.frame(), codecSpecificInfo: nil, frameTypes: [Self.delta])
        _ = enc.encode(Self.frame(), codecSpecificInfo: nil, frameTypes: [Self.delta])
        XCTAssertEqual(fake.types, [[Self.key], [Self.delta]])
    }

    func testFrameTypesForAllLayers() {
        XCTAssertEqual(KeyframeOnRequestEncoder.frameTypes([Self.delta, Self.delta], forceKey: true), [Self.key, Self.key])
        XCTAssertEqual(KeyframeOnRequestEncoder.frameTypes([], forceKey: true), [Self.key])
        XCTAssertEqual(KeyframeOnRequestEncoder.frameTypes([Self.delta], forceKey: false), [Self.delta])
    }

    /// HEVC first when this machine can encode it, then H.264 ahead of the rest; both wrapped.
    func testFactoryWrapsHEVCAndH264AndKeepsThemFirst() throws {
        let base = RTCDefaultVideoEncoderFactory()
        if let h264 = base.supportedCodecs().first(where: { $0.name == kRTCVideoCodecH264Name }) { base.preferredCodec = h264 }
        let f = KeyframeOnRequestEncoderFactory(base: base)
        let names = f.supportedCodecs().map(\.name)
        let expected = HEVCSupport.encoderAvailable ? [HEVCSupport.codecName, kRTCVideoCodecH264Name] : [kRTCVideoCodecH264Name]
        XCTAssertEqual(Array(names.prefix(expected.count)), expected)
        for info in f.supportedCodecs().prefix(expected.count) {
            XCTAssertTrue(f.createEncoder(info) is KeyframeOnRequestEncoder, info.name)
        }
    }

    /// The real VideoToolbox H.264 encoder emits a keyframe for the forced frame.
    func testRealH264EncoderHonoursTheRequest() throws {
        let base = RTCDefaultVideoEncoderFactory()
        let info = try XCTUnwrap(base.supportedCodecs().first { $0.name == kRTCVideoCodecH264Name })
        let enc = KeyframeOnRequestEncoder(base: try XCTUnwrap(base.createEncoder(info)))
        let lock = NSLock()
        var kinds: [RTCFrameType] = []
        let done = expectation(description: "frames")
        done.expectedFulfillmentCount = 6
        enc.setCallback { image, _ in
            lock.withLock { kinds.append(image.frameType) }
            done.fulfill()
            return true
        }
        let s = RTCVideoEncoderSettings()
        s.name = kRTCVideoCodecH264Name
        s.width = 64; s.height = 64
        s.startBitrate = 300; s.maxBitrate = 1000; s.minBitrate = 100
        s.maxFramerate = 30
        s.mode = .screensharing
        XCTAssertEqual(enc.startEncode(with: s, numberOfCores: 1), 0)
        for i in 0..<6 {
            if i == 4 { KeyframeRequests.request() }
            _ = enc.encode(Self.frame(Int64(i) * 33_000_000), codecSpecificInfo: nil, frameTypes: [Self.delta])
        }
        wait(for: [done], timeout: 5)
        _ = enc.release()
        let got = lock.withLock { kinds }
        XCTAssertEqual(got.first, .videoFrameKey, "first frame is a keyframe")
        XCTAssertEqual(Array(got[1..<4]), [.videoFrameDelta, .videoFrameDelta, .videoFrameDelta])
        XCTAssertEqual(got[4], .videoFrameKey, "the frame after the request is a keyframe")
    }
}
