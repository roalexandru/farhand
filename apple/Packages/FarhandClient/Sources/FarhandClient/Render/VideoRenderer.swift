import CoreImage
import CoreVideo
import Foundation
import Metal
import MetalKit
import QuartzCore
@preconcurrency import WebRTC

/// Receives decoded WebRTC frames and draws them with Metal using the viewport
/// transform. Keeps the last frame, so a stalled stream shows a frozen image,
/// never black.
public final class FarhandVideoView: MTKView, RTCVideoRenderer, MTKViewDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var latest: RTCVideoFrame?
    private var frameDirty = false
    private var textureCache: CVMetalTextureCache?
    private var queue: MTLCommandQueue?
    private var nv12Pipeline: MTLRenderPipelineState?
    private var i420Pipeline: MTLRenderPipelineState?
    private var lastTextures: [MTLTexture] = []
    private var lastIsNV12 = true
    private var lastVideoRange = true
    private var quadTransform: (Float, Float, Float, Float) = (1, 1, 0, 0)

    /// Called on the main queue with the decoded frame size when it changes.
    public var onVideoSize: ((CGSize) -> Void)?
    /// Called on the main queue for each new frame drawn (first-frame + recovery timing).
    public var onFrame: (() -> Void)?
    public private(set) var videoSize: CGSize = .zero
    public private(set) var framesDrawn = 0

    public init() {
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: .zero, device: device)
        setup()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        guard let device else { return }
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = false
        preferredFramesPerSecond = 120
        delegate = self
        #if os(macOS)
        layer?.isOpaque = true
        #else
        isOpaque = true
        #endif
        clearColor = MTLClearColor(red: 11 / 255, green: 13 / 255, blue: 16 / 255, alpha: 1)
        queue = device.makeCommandQueue()
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
        do {
            let lib = try device.makeLibrary(source: Self.shaderSource, options: nil)
            nv12Pipeline = try makePipeline(device, lib, fragment: "fh_nv12")
            i420Pipeline = try makePipeline(device, lib, fragment: "fh_i420")
        } catch {
            assertionFailure("shader compile failed: \(error)")
        }
    }

    private func makePipeline(_ device: MTLDevice, _ lib: MTLLibrary, fragment: String) throws -> MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "fh_vertex")
        d.fragmentFunction = lib.makeFunction(name: fragment)
        d.colorAttachments[0].pixelFormat = colorPixelFormat
        return try device.makeRenderPipelineState(descriptor: d)
    }

    /// Update where the video is drawn (from `Viewport.ndcTransform`) and redraw.
    public func setTransform(_ t: (Float, Float, Float, Float)) {
        lock.lock()
        quadTransform = t
        lock.unlock()
        requestDraw()
    }

    // MARK: RTCVideoRenderer (called on WebRTC's decode thread)

    public func setSize(_ size: CGSize) {
        DispatchQueue.main.async {
            if self.videoSize != size {
                self.videoSize = size
                self.onVideoSize?(size)
            }
        }
    }

    public func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        lock.lock()
        latest = frame
        frameDirty = true
        lock.unlock()
        requestDraw()
    }

    private func requestDraw() {
        DispatchQueue.main.async { self.draw() }
    }

    // MARK: MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { requestDraw() }

    public func draw(in view: MTKView) {
        lock.lock()
        let frame = latest
        let dirty = frameDirty
        frameDirty = false
        let t = quadTransform
        lock.unlock()

        if dirty, let frame { upload(frame) }
        guard let queue, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }
        encode(cmd, pass: pass, transform: t)
        cmd.present(drawable)
        cmd.commit()
        if dirty, frame != nil {
            framesDrawn += 1
            onFrame?()
        }
    }

    private func encode(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor, transform t: (Float, Float, Float, Float)) {
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !lastTextures.isEmpty, let pipeline = lastIsNV12 ? nv12Pipeline : i420Pipeline {
            enc.setRenderPipelineState(pipeline)
            var u: [Float] = [t.0, t.1, t.2, t.3]
            enc.setVertexBytes(&u, length: MemoryLayout<Float>.size * 4, index: 0)
            for (i, tex) in lastTextures.enumerated() { enc.setFragmentTexture(tex, index: i) }
            var range: UInt32 = lastVideoRange ? 1 : 0
            enc.setFragmentBytes(&range, length: 4, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
    }

    var pipelinesReady: Bool { nv12Pipeline != nil && i420Pipeline != nil }

    /// Test hook: draw the latest frame into an offscreen BGRA texture and read it back.
    func renderOffscreen(width: Int, height: Int) -> [UInt8]? {
        guard let device, let queue else { return nil }
        lock.lock()
        let frame = latest
        lock.unlock()
        if let frame { upload(frame) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorPixelFormat, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let target = device.makeTexture(descriptor: d), let cmd = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clearColor
        pass.colorAttachments[0].storeAction = .store
        encode(cmd, pass: pass, transform: quadTransform)
        cmd.commit()
        cmd.waitUntilCompleted()
        var out = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&out, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return out
    }

    private func upload(_ frame: RTCVideoFrame) {
        guard let device, let cache = textureCache else { return }
        if let cv = frame.buffer as? RTCCVPixelBuffer {
            let pb = cv.pixelBuffer
            let fmt = CVPixelBufferGetPixelFormatType(pb)
            guard fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else {
                return uploadI420(frame.buffer.toI420(), device: device)
            }
            func tex(_ plane: Int, _ format: MTLPixelFormat) -> MTLTexture? {
                var out: CVMetalTexture?
                let w = CVPixelBufferGetWidthOfPlane(pb, plane), h = CVPixelBufferGetHeightOfPlane(pb, plane)
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, format, w, h, plane, &out)
                return out.flatMap(CVMetalTextureGetTexture)
            }
            guard let y = tex(0, .r8Unorm), let uv = tex(1, .rg8Unorm) else { return }
            lastTextures = [y, uv]
            lastIsNV12 = true
            lastVideoRange = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        } else {
            uploadI420(frame.buffer.toI420(), device: device)
        }
    }

    private func uploadI420(_ b: RTCI420BufferProtocol, device: MTLDevice) {
        func tex(_ data: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ stride: Int32) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
            d.usage = .shaderRead
            let t = device.makeTexture(descriptor: d)
            t?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: Int(stride))
            return t
        }
        let w = Int(b.width), h = Int(b.height), cw = Int(b.chromaWidth), ch = Int(b.chromaHeight)
        guard let y = tex(b.dataY, w, h, b.strideY), let u = tex(b.dataU, cw, ch, b.strideU), let v = tex(b.dataV, cw, ch, b.strideV) else { return }
        lastTextures = [y, u, v]
        lastIsNV12 = false
        lastVideoRange = true
    }

    /// The latest frame as a CGImage (for the "last screenshot" and the blur-to-sharp transition).
    public func snapshot(maxWidth: CGFloat = 1280) -> CGImage? {
        lock.lock()
        let frame = latest
        lock.unlock()
        guard let frame else { return nil }
        let ci: CIImage
        if let cv = frame.buffer as? RTCCVPixelBuffer {
            ci = CIImage(cvPixelBuffer: cv.pixelBuffer)
        } else {
            return nil
        }
        let s = min(1, maxWidth / ci.extent.width)
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(scaled, from: scaled.extent)
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 pos [[position]]; float2 uv; };
    vertex VOut fh_vertex(uint vid [[vertex_id]], constant float4 &t [[buffer(0)]]) {
        float2 p[4] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(1,1) };
        float2 uv[4] = { float2(0,1), float2(1,1), float2(0,0), float2(1,0) };
        VOut o;
        o.pos = float4(p[vid].x * t.x + t.z, p[vid].y * t.y + t.w, 0, 1);
        o.uv = uv[vid];
        return o;
    }
    static float3 yuv2rgb(float y, float u, float v, uint videoRange) {
        if (videoRange == 1) { y = (y - 16.0/255.0) * (255.0/219.0); u = (u - 128.0/255.0) * (255.0/224.0); v = (v - 128.0/255.0) * (255.0/224.0); }
        else { u -= 0.5; v -= 0.5; }
        // BT.709
        return saturate(float3(y + 1.5748 * v, y - 0.1873 * u - 0.4681 * v, y + 1.8556 * u));
    }
    fragment float4 fh_nv12(VOut in [[stage_in]], texture2d<float> yT [[texture(0)]], texture2d<float> uvT [[texture(1)]], constant uint &range [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float y = yT.sample(s, in.uv).r; float2 uv = uvT.sample(s, in.uv).rg;
        return float4(yuv2rgb(y, uv.x, uv.y, range), 1);
    }
    fragment float4 fh_i420(VOut in [[stage_in]], texture2d<float> yT [[texture(0)]], texture2d<float> uT [[texture(1)]], texture2d<float> vT [[texture(2)]], constant uint &range [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        return float4(yuv2rgb(yT.sample(s, in.uv).r, uT.sample(s, in.uv).r, vT.sample(s, in.uv).r, range), 1);
    }
    """
}
