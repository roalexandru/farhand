import Foundation
@preconcurrency import WebRTC

/// Lets the host force the next encoded video frame to be a keyframe. libwebrtc only
/// sends one when the receiver's RTCP asks for it, which after a network switch (Wi-Fi
/// → cellular) can take seconds: the phone's recovery waited 6.9–9 s for its first
/// frame on 2026-11-28, with the restart answered in under 1 s. The client's
/// `KeyframeRequest` and the host's own ICE restart handling now call `request()`.
public enum KeyframeRequests {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var generation = 0

    /// The next frame each live encoder produces is a keyframe.
    public static func request() { lock.withLock { generation += 1 } }

    static var current: Int { lock.withLock { generation } }
}

/// The default encoder factory, with every encoder wrapped in `KeyframeOnRequestEncoder`.
final class KeyframeOnRequestEncoderFactory: NSObject, RTCVideoEncoderFactory {
    let base: RTCDefaultVideoEncoderFactory

    init(base: RTCDefaultVideoEncoderFactory) { self.base = base }

    func createEncoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoEncoder)? {
        if info.name == HEVCSupport.codecName { return HEVCSupport.encoderAvailable ? KeyframeOnRequestEncoder(base: HEVCEncoder()) : nil }
        return base.createEncoder(info).map { KeyframeOnRequestEncoder(base: $0) }
    }

    /// HEVC (VideoToolbox, ours) is offered only where a hardware encoder exists.
    func supportedCodecs() -> [RTCVideoCodecInfo] {
        (HEVCSupport.encoderAvailable ? [HEVCSupport.codecInfo] : []) + base.supportedCodecs()
    }
}

/// Forwards to the real encoder; turns the first frame after a `KeyframeRequests.request()`
/// into a keyframe. `encode` runs on the encoder's own queue.
final class KeyframeOnRequestEncoder: NSObject, RTCVideoEncoder, @unchecked Sendable {
    let base: any RTCVideoEncoder
    private var seen = KeyframeRequests.current

    init(base: any RTCVideoEncoder) { self.base = base }

    static func frameTypes(_ types: [NSNumber], forceKey: Bool) -> [NSNumber] {
        guard forceKey else { return types }
        let key = NSNumber(value: RTCFrameType.videoFrameKey.rawValue)
        return types.isEmpty ? [key] : types.map { _ in key }
    }

    func encode(_ frame: RTCVideoFrame, codecSpecificInfo info: (any RTCCodecSpecificInfo)?, frameTypes: [NSNumber]) -> Int {
        let now = KeyframeRequests.current
        let force = now != seen
        seen = now
        return base.encode(frame, codecSpecificInfo: info, frameTypes: Self.frameTypes(frameTypes, forceKey: force))
    }

    func setCallback(_ callback: RTCVideoEncoderCallback?) { base.setCallback(callback) }
    func startEncode(with settings: RTCVideoEncoderSettings, numberOfCores: Int32) -> Int {
        base.startEncode(with: settings, numberOfCores: numberOfCores)
    }
    func release() -> Int { base.release() }
    func setBitrate(_ bitrateKbit: UInt32, framerate: UInt32) -> Int32 { base.setBitrate(bitrateKbit, framerate: framerate) }
    func implementationName() -> String { base.implementationName() }
    func scalingSettings() -> RTCVideoEncoderQpThresholds? { base.scalingSettings() }
    var resolutionAlignment: Int { base.resolutionAlignment }
    var applyAlignmentToAllSimulcastLayers: Bool { base.applyAlignmentToAllSimulcastLayers }
    var supportsNativeHandle: Bool { base.supportsNativeHandle }
}
