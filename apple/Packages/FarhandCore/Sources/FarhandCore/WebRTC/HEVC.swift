import CoreMedia
import CoreVideo
import Foundation
import os
import VideoToolbox
@preconcurrency import WebRTC

/// HEVC (H.265) through VideoToolbox. The pinned WebRTC build packetizes H.265 (RFC 7798)
/// but ships no H.265 encoder or decoder for Apple platforms, so these are ours. HEVC
/// keeps small text sharper than H.264 at the same bitrate. Both sides offer it only
/// where hardware supports it, and a peer without it negotiates H.264 as before.
public enum HEVCSupport {
    public static let codecName = "H265"
    /// Main profile, main tier, level 5.1 (4096x2176 at 60 fps), single RTP stream.
    static let codecInfo = RTCVideoCodecInfo(name: codecName, parameters: [
        "profile-id": "1", "tier-flag": "0", "level-id": "153", "tx-mode": "SRST",
    ])

    /// UserDefaults key of the "Use HEVC" setting. Off: this device leaves HEVC out of its
    /// codec preferences, so its sessions use H.264.
    public static let preferenceKey = "video.hevc"

    /// The setting's value until someone changes it: on for the Mac, off for iPhone and iPad.
    /// A real iPhone decoded 1–2 frames of a whole HEVC session and then stayed black; with
    /// HEVC off (H.264) the same phone and Mac showed the screen in 1–2 s (2026-11-29). The
    /// Mac client decodes the same stream at full rate, so only iOS defaults to off until
    /// HEVC is verified on a real iPhone.
    #if os(iOS)
    public static let defaultEnabled = false
    #else
    public static let defaultEnabled = true
    #endif

    /// HEVC goes into this device's codec preferences.
    public static var enabled: Bool {
        decoderAvailable && encoderAvailable && (UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? defaultEnabled)
    }

    public static let decoderAvailable: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)

    /// A hardware HEVC encoder exists (every Apple silicon Mac and recent iPhone).
    /// Asks VideoToolbox for a hardware encoder (iOS has no other; the key needs iOS 17.4).
    static var requireHardware: [CFString: Any] {
        if #available(iOS 17.4, macOS 10.15, *) {
            return [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        }
        return [:]
    }

    public static let encoderAvailable: Bool = {
        var session: VTCompressionSession?
        let spec = requireHardware as CFDictionary
        let status = VTCompressionSessionCreate(allocator: nil, width: 1280, height: 720, codecType: kCMVideoCodecType_HEVC,
                                                encoderSpecification: spec, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                                compressionSessionOut: &session)
        if let session { VTCompressionSessionInvalidate(session) }
        return status == noErr && session != nil
    }()
}

/// WebRTC return codes (modules/video_coding/include/video_error_codes.h).
enum VideoCodecStatus {
    static let ok = 0
    static let error = -1
    static let uninitialized = -7
}

/// No codec-specific fields: the RTP packetizer is chosen from the negotiated payload name.
final class HEVCCodecSpecificInfo: NSObject, RTCCodecSpecificInfo {}

/// Annex B (start codes, as RTP carries H.265) <-> length-prefixed NAL units (as
/// VideoToolbox wants them).
enum AnnexB {
    static let startCode: [UInt8] = [0, 0, 0, 1]

    /// The NAL units in an Annex B stream, without their start codes.
    static func split(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var units: [Data] = []
        var start: Int?
        var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                if let s = start {
                    var end = i
                    while end > s, bytes[end - 1] == 0 { end -= 1 }   // trailing zero of a 4-byte start code
                    if end > s { units.append(Data(bytes[s..<end])) }
                }
                i += 3
                start = i
                continue
            }
            i += 1
        }
        if let s = start, s < bytes.count { units.append(Data(bytes[s...])) }
        return units
    }

    /// Length-prefixed (4-byte big-endian) NAL units to Annex B.
    static func fromLengthPrefixed(_ data: Data, lengthSize: Int = 4) -> Data? {
        var out = Data(capacity: data.count + 16)
        var i = data.startIndex
        while i < data.endIndex {
            guard data.endIndex - i >= lengthSize else { return nil }
            var len = 0
            for k in 0..<lengthSize { len = len << 8 | Int(data[i + k]) }
            i += lengthSize
            guard len > 0, data.endIndex - i >= len else { return nil }
            out.append(contentsOf: startCode)
            out.append(data[i..<(i + len)])
            i += len
        }
        return out
    }

    /// HEVC NAL unit type (bits 1-6 of the first header byte).
    static func hevcType(_ unit: Data) -> UInt8 {
        unit.isEmpty ? 0xFF : (unit[unit.startIndex] >> 1) & 0x3F
    }
}

/// How the encoder sharpens a screen that stopped changing. VideoToolbox's rate control
/// spends the bitrate on motion and then sends nothing for a static screen, so text
/// scrolled at 8 Mbit/s stayed at 22 dB PSNR (unreadably soft) once it stopped. From the
/// `afterRepeats`-th copy of the same captured frame (the capture side re-sends a static
/// screen every 200 ms) the quantizer is capped one rung of `ladder` lower per copy, so
/// the picture converges to near lossless over a few frames, each coding only what the
/// previous one left, instead of in one burst that would hold up the next mouse move.
/// Below `minBitrateBps` it isn't done at all; the cap is lifted when the screen changes.
struct StillRefinePolicy: Equatable {
    /// 2 copies = still for 400 ms: a short pause while typing or pointing doesn't trigger it.
    var afterRepeats = 2
    var ladder = [30, 24]
    /// Slower links stop at a higher quantizer (smaller frames).
    var reducedLadder = [32, 28]
    var fullBitrateBps = 6_000_000
    var minBitrateBps = 2_000_000
    /// Quantizer cap while the screen moves: the encoder's own choice.
    var motionQP = 51

    enum Step: Equatable { case none, refine(qp: Int), restore }

    /// The step for a frame that is the `repeats`-th copy of the previous one (0: new
    /// content), given the rungs already applied (`level`, 0 = none).
    static func step(repeats: Int, level: Int, bitrateBps: Int, policy: StillRefinePolicy) -> Step {
        if repeats == 0 { return level > 0 ? .restore : .none }
        guard bitrateBps >= policy.minBitrateBps else { return .none }
        let rungs = bitrateBps >= policy.fullBitrateBps ? policy.ladder : policy.reducedLadder
        let want = min(repeats - policy.afterRepeats + 1, rungs.count)
        guard want > level else { return .none }
        return .refine(qp: rungs[want - 1])
    }
}

/// Hardware HEVC encoder (realtime, no B-frames, keyframes only on request).
final class HEVCEncoder: NSObject, RTCVideoEncoder, @unchecked Sendable {
    private let lock = NSLock()
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "hevc")
    private var session: VTCompressionSession?
    /// Separate from `lock`: VideoToolbox may deliver output while `encode` holds `lock`.
    private let callbackLock = NSLock()
    private var callback: RTCVideoEncoderCallback?
    private var width: Int32 = 0
    private var height: Int32 = 0
    private var bitrateBps = 2_000_000
    private var fps = 30
    private var screenshare = true
    private var scaleBuffer: [UInt8] = []
    private var lastSource: CVPixelBuffer?
    private var repeats = 0
    private var refineLevel = 0
    private var qpCapSupported = true
    var refinePolicy = StillRefinePolicy()

    func setCallback(_ callback: RTCVideoEncoderCallback?) { callbackLock.withLock { self.callback = callback } }

    func startEncode(with settings: RTCVideoEncoderSettings, numberOfCores: Int32) -> Int {
        lock.withLock {
            width = Int32(settings.width)
            height = Int32(settings.height)
            if settings.startBitrate > 0 { bitrateBps = Int(settings.startBitrate) * 1000 }
            if settings.maxFramerate > 0 { fps = Int(settings.maxFramerate) }
            screenshare = settings.mode == .screensharing
            return makeSessionLocked() ? VideoCodecStatus.ok : VideoCodecStatus.error
        }
    }

    func release() -> Int {
        lock.withLock {
            if let session { VTCompressionSessionInvalidate(session) }
            session = nil
            lastSource = nil
        }
        return VideoCodecStatus.ok
    }

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    private func makeSessionLocked() -> Bool {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        guard width > 0, height > 0 else { return false }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        // Low-latency rate control where the OS offers it for HEVC; plain hardware otherwise.
        let hw = HEVCSupport.requireHardware
        let specs: [[CFString: Any]] = [
            hw.merging([kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true]) { a, _ in a },
            hw,
        ]
        for spec in specs {
            var s: VTCompressionSession?
            let status = VTCompressionSessionCreate(allocator: nil, width: width, height: height, codecType: kCMVideoCodecType_HEVC,
                                                    encoderSpecification: spec as CFDictionary, imageBufferAttributes: attrs as CFDictionary,
                                                    compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                                    compressionSessionOut: &s)
            guard status == noErr, let s else { continue }
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 7200 as CFNumber)
            VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 240 as CFNumber)
            session = s
            applyRatesLocked()
            VTCompressionSessionPrepareToEncodeFrames(s)
            repeats = 0
            refineLevel = 0
            lastSource = nil
            log.info("HEVC encoder \(self.width)x\(self.height) lowLatency=\(spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] != nil)")
            return true
        }
        log.error("HEVC encoder could not be created at \(self.width)x\(self.height)")
        return false
    }

    private func applyRatesLocked() {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrateBps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        // Allow short bursts (a full-screen change) up to 1.5x the average over one second.
        let limits = [Int(Double(bitrateBps) * 1.5 / 8), 1] as CFArray
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
    }

    private func setMaxQPLocked(_ qp: Int) {
        guard let session, qpCapSupported else { return }
        let status = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxAllowedFrameQP, value: qp as CFNumber)
        if status != noErr {
            qpCapSupported = false
            log.notice("HEVC encoder ignores MaxAllowedFrameQP (\(status)); still screens rely on rate control")
        }
    }

    func setBitrate(_ bitrateKbit: UInt32, framerate: UInt32) -> Int32 {
        lock.withLock {
            if bitrateKbit > 0 { bitrateBps = Int(bitrateKbit) * 1000 }
            if framerate > 0 { fps = Int(framerate) }
            applyRatesLocked()
        }
        return Int32(VideoCodecStatus.ok)
    }

    func encode(_ frame: RTCVideoFrame, codecSpecificInfo info: (any RTCCodecSpecificInfo)?, frameTypes: [NSNumber]) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard callbackLock.withLock({ callback != nil }) else { return VideoCodecStatus.uninitialized }
        guard let rtc = frame.buffer as? RTCCVPixelBuffer else { return VideoCodecStatus.error }
        if frame.width != width || frame.height != height || session == nil {
            width = frame.width
            height = frame.height
            guard makeSessionLocked() else { return VideoCodecStatus.error }
        }
        guard let session else { return VideoCodecStatus.error }

        // The source adapts frames lazily (crop/scale info on the buffer): do it here.
        var pixelBuffer = rtc.pixelBuffer
        if rtc.requiresCropping() || rtc.requiresScaling(toWidth: frame.width, height: frame.height) {
            guard let pool = VTCompressionSessionGetPixelBufferPool(session) else { return VideoCodecStatus.error }
            var out: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else { return VideoCodecStatus.error }
            let need = Int(rtc.bufferSizeForCroppingAndScaling(toWidth: frame.width, height: frame.height))
            if scaleBuffer.count < need { scaleBuffer = [UInt8](repeating: 0, count: need) }
            let ok = need > 0 ? scaleBuffer.withUnsafeMutableBufferPointer { rtc.cropAndScale(to: out, withTempBuffer: $0.baseAddress) }
                              : rtc.cropAndScale(to: out, withTempBuffer: nil)
            guard ok else { return VideoCodecStatus.error }
            pixelBuffer = out
        }

        // Still-screen refinement (StillRefinePolicy).
        let source = rtc.pixelBuffer
        repeats = (lastSource.map { $0 === source } ?? false) ? repeats + 1 : 0
        lastSource = source
        switch StillRefinePolicy.step(repeats: repeats, level: refineLevel, bitrateBps: bitrateBps, policy: refinePolicy) {
        case .refine(let qp): setMaxQPLocked(qp); refineLevel += 1
        case .restore: setMaxQPLocked(refinePolicy.motionQP); refineLevel = 0
        case .none: break
        }

        let key = frameTypes.contains { $0.uintValue == RTCFrameType.videoFrameKey.rawValue }
        let props = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        let pts = CMTime(value: frame.timeStampNs, timescale: 1_000_000_000)
        let rtpTimestamp = UInt32(bitPattern: frame.timeStamp)
        let captureMs = frame.timeStampNs / 1_000_000
        let rotation = frame.rotation
        let w = width, h = height, screen = screenshare
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
                                                     duration: .invalid, frameProperties: props, infoFlagsOut: nil) {
            [weak self] status, _, sample in
            guard let self, status == noErr, let sample else { return }
            self.emit(sample, rtpTimestamp: rtpTimestamp, captureMs: captureMs, width: w, height: h, rotation: rotation, screenshare: screen)
        }
        if status == kVTInvalidSessionErr {
            // The encoder went away (e.g. GPU reset): rebuild on the next frame.
            VTCompressionSessionInvalidate(session)
            self.session = nil
        }
        return status == noErr ? VideoCodecStatus.ok : VideoCodecStatus.error
    }

    private func emit(_ sample: CMSampleBuffer, rtpTimestamp: UInt32, captureMs: Int64, width: Int32, height: Int32,
                      rotation: RTCVideoRotation, screenshare: Bool) {
        guard let data = Self.annexB(from: sample) else { return }
        let image = RTCEncodedImage()
        image.buffer = data.bytes
        image.encodedWidth = width
        image.encodedHeight = height
        image.timeStamp = rtpTimestamp
        image.captureTimeMs = captureMs
        image.frameType = data.isKey ? .videoFrameKey : .videoFrameDelta
        image.rotation = rotation
        image.qp = NSNumber(value: -1)
        image.contentType = screenshare ? .screenshare : .unspecified
        let cb = callbackLock.withLock { callback }
        _ = cb?(image, HEVCCodecSpecificInfo())
    }

    /// The encoded frame as Annex B; keyframes start with VPS, SPS and PPS.
    static func annexB(from sample: CMSampleBuffer) -> (bytes: Data, isKey: Bool)? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var isKey = true
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
           let notSync = atts.first?[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKey = !notSync
        }
        var out = Data()
        var lengthSize: Int32 = 4
        if let fmt = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                               nalUnitHeaderLengthOut: &lengthSize)
            if isKey {
                for i in 0..<count {
                    var ptr: UnsafePointer<UInt8>?
                    var size = 0
                    guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                                                             parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                             nalUnitHeaderLengthOut: nil) == noErr, let ptr else { return nil }
                    out.append(contentsOf: AnnexB.startCode)
                    out.append(ptr, count: size)
                }
            }
        }
        let length = CMBlockBufferGetDataLength(block)
        var payload = Data(count: length)
        let copied = payload.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        guard copied == noErr, let units = AnnexB.fromLengthPrefixed(payload, lengthSize: Int(lengthSize)) else { return nil }
        out.append(units)
        return (out, isKey)
    }

    func implementationName() -> String { "VideoToolbox HEVC" }
    func scalingSettings() -> RTCVideoEncoderQpThresholds? { nil }
    var resolutionAlignment: Int { 2 }
    var applyAlignmentToAllSimulcastLayers: Bool { false }
    var supportsNativeHandle: Bool { true }
}

/// Hardware HEVC decoder. Output is NV12 (full range), which the Metal renderer draws.
final class HEVCDecoder: NSObject, RTCVideoDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "hevc")
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    /// Separate from `lock`: VideoToolbox may deliver output while `decode` holds `lock`.
    private let callbackLock = NSLock()
    private var callback: RTCVideoDecoderCallback?
    private var parameterSets: [Data] = []
    /// Set when VideoToolbox failed a frame after `decode` returned (asynchronous decoding),
    /// e.g. a reference frame lost on a lossy path. Every later frame until a keyframe would
    /// fail the same way without a word, so `decode` refuses them with an error: that makes
    /// WebRTC ask the sender for a keyframe. Unreported, an iPhone on the relay decoded
    /// 1–2 frames in a whole session (2026-11-29).
    private var needsKeyframe = false
    private var failures = 0

    func setCallback(_ callback: @escaping RTCVideoDecoderCallback) { callbackLock.withLock { self.callback = callback } }
    func startDecode(withNumberOfCores numberOfCores: Int32) -> Int { VideoCodecStatus.ok }

    func release() -> Int {
        lock.withLock { resetLocked() }
        return VideoCodecStatus.ok
    }

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    private func resetLocked() {
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        format = nil
    }

    func decode(_ encodedImage: RTCEncodedImage, missingFrames: Bool, codecSpecificInfo info: (any RTCCodecSpecificInfo)?,
                renderTimeMs: Int64) -> Int {
        var vps: Data?, sps: Data?, pps: Data?
        var payload = Data()
        for unit in AnnexB.split(encodedImage.buffer) {
            switch AnnexB.hevcType(unit) {
            case 32: vps = unit
            case 33: sps = unit
            case 34: pps = unit
            default:
                var len = UInt32(unit.count).bigEndian
                payload.append(Data(bytes: &len, count: 4))
                payload.append(unit)
            }
        }
        // The lock covers only the session; VideoToolbox runs outside it, because the
        // output handler can lead WebRTC straight back into decode() on this thread.
        let current: (VTDecompressionSession, CMVideoFormatDescription)? = lock.withLock {
            if let vps, let sps, let pps, [vps, sps, pps] != parameterSets || session == nil {
                parameterSets = [vps, sps, pps]
                guard makeSessionLocked() else { return nil }
            }
            guard let session, let format else { return nil }
            return (session, format)
        }
        // No parameter sets yet: an error makes WebRTC ask the sender for a keyframe.
        guard let (session, format) = current else { return VideoCodecStatus.error }
        let isKey = encodedImage.frameType == .videoFrameKey
        let refuse = lock.withLock {
            if isKey { needsKeyframe = false }
            return needsKeyframe
        }
        if refuse { return VideoCodecStatus.error }
        guard !payload.isEmpty else { return VideoCodecStatus.ok }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: payload.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: payload.count, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return VideoCodecStatus.error }
        let copied = payload.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: payload.count) }
        guard copied == noErr else { return VideoCodecStatus.error }
        var sample: CMSampleBuffer?
        var size = payload.count
        let ts = encodedImage.timeStamp
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(ts), timescale: 90_000),
                                        decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return VideoCodecStatus.error }
        let rotation = encodedImage.rotation
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression],
                                                       infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            guard status == noErr, let image else {
                // A dropped frame (status noErr, no image) needs nothing; a failure does.
                if status != noErr { self.asyncFailure(status, session: session) }
                return
            }
            let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: image), rotation: rotation,
                                      timeStampNs: Int64(Double(ts) / 90_000 * 1_000_000_000))
            frame.timeStamp = Int32(bitPattern: ts)
            let cb = self.callbackLock.withLock { self.callback }
            cb?(frame)
        }
        if status == kVTInvalidSessionErr {
            // iOS tears decoders down in the background: rebuild from the next keyframe.
            lock.withLock { if self.session === session { resetLocked() } }
            return VideoCodecStatus.error
        }
        return status == noErr ? VideoCodecStatus.ok : VideoCodecStatus.error
    }

    private func asyncFailure(_ status: OSStatus, session failed: VTDecompressionSession) {
        let n: Int = lock.withLock {
            needsKeyframe = true
            failures += 1
            // Torn down (e.g. in the background): rebuild from the keyframe.
            if status == kVTInvalidSessionErr, session === failed { session = nil; format = nil }
            return failures
        }
        if n <= 3 || n % 100 == 0 { log.error("HEVC frame failed to decode (\(status)), \(n) so far: asking for a keyframe") }
    }

    private func makeSessionLocked() -> Bool {
        resetLocked()
        let sets = parameterSets
        var fmt: CMVideoFormatDescription?
        let status: OSStatus = sets[0].withUnsafeBytes { v in
            sets[1].withUnsafeBytes { s in
                sets[2].withUnsafeBytes { p in
                    let ptrs = [v, s, p].map { $0.bindMemory(to: UInt8.self).baseAddress! }
                    let sizes = sets.map(\.count)
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3,
                                                                               parameterSetPointers: ptrs, parameterSetSizes: sizes,
                                                                               nalUnitHeaderLength: 4, extensions: nil,
                                                                               formatDescriptionOut: &fmt)
                }
            }
        }
        guard status == noErr, let fmt else {
            log.error("HEVC parameter sets rejected (\(status))")
            return false
        }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var s: VTDecompressionSession?
        let created = VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: nil,
                                                   imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                                   decompressionSessionOut: &s)
        guard created == noErr, let s else {
            log.error("HEVC decoder could not be created (\(created))")
            return false
        }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = s
        format = fmt
        return true
    }

    func implementationName() -> String { "VideoToolbox HEVC" }
}

/// The default decoders plus HEVC.
final class FarhandDecoderFactory: NSObject, RTCVideoDecoderFactory {
    let base: RTCDefaultVideoDecoderFactory

    init(base: RTCDefaultVideoDecoderFactory) { self.base = base }

    func createDecoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoDecoder)? {
        if info.name == HEVCSupport.codecName { return HEVCSupport.decoderAvailable ? HEVCDecoder() : nil }
        return base.createDecoder(info)
    }

    func supportedCodecs() -> [RTCVideoCodecInfo] {
        (HEVCSupport.decoderAvailable ? [HEVCSupport.codecInfo] : []) + base.supportedCodecs()
    }
}
