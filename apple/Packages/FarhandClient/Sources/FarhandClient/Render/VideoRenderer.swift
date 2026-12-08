import CoreImage
import CoreVideo
import FarhandCore
import Foundation
import Metal
import MetalKit
import QuartzCore
@preconcurrency import WebRTC

/// Receives decoded WebRTC frames and draws them with Metal using the viewport
/// transform. Keeps the last frame, so a stalled stream shows a frozen image,
/// never black.
///
/// Zoom detail (`ZoomDetail`): frames of an area carry a marker naming it. They are drawn
/// over the last whole-display frame, exactly where that area is, so what is seen and
/// where a click lands always agree; a frame whose area isn't known yet is skipped.
public final class FarhandVideoView: MTKView, RTCVideoRenderer, MTKViewDelegate, @unchecked Sendable {
    /// What one frame's textures are.
    private struct Layer {
        var textures: [MTLTexture]
        var isNV12: Bool
        var videoRange: Bool
    }

    private let lock = NSLock()
    /// The latest whole-display frame (lock).
    private var latest: RTCVideoFrame?
    private var frameDirty = false
    /// The latest frame of an area and that area (lock); nil once a whole frame comes.
    private var areaFrame: (frame: RTCVideoFrame, area: ZoomDetail.Area, generation: UInt8)?
    private var areaDirty = false
    /// Areas the host said it streams, by generation (lock).
    private var areas: [UInt8: ZoomDetail.Area] = [:]
    /// The host offers zoom detail: every frame's marker is read, since an area's first
    /// frames may land before its ViewportApplied (lock).
    private var markersPossible = false
    /// An area is asked for: a frame without a marker counts as whole only if it has the
    /// whole picture's shape (lock).
    private var expectingArea = false
    /// Shape of the last whole frame (lock).
    private var wholeSize: CGSize = .zero
    private var textureCache: CVMetalTextureCache?
    private var queue: MTLCommandQueue?
    private var nv12Pipeline: MTLRenderPipelineState?
    private var i420Pipeline: MTLRenderPipelineState?
    private var fullLayer: Layer?
    private var areaLayer: Layer?
    /// The area `areaLayer` shows (main queue, with the layers).
    private var drawnArea: ZoomDetail.Area?
    private var quadTransform: (Float, Float, Float, Float) = (1, 1, 0, 0)

    /// Called on the main queue with the decoded frame size when it changes (whole-display
    /// frames only: an area's frames don't change what the display looks like).
    public var onVideoSize: ((CGSize) -> Void)?
    /// Called on the main queue for each new frame drawn (first-frame + recovery timing).
    public var onFrame: (() -> Void)?
    /// Called on the main queue when a frame of area `generation` was drawn.
    public var onAreaFrame: ((UInt8) -> Void)?
    /// Called on the main queue when a whole-display frame was drawn with no area over it.
    public var onWholeFrame: (() -> Void)?
    public private(set) var videoSize: CGSize = .zero
    public private(set) var framesDrawn = 0
    /// Frames skipped because their area wasn't known (tests, diagnostics).
    public private(set) var framesSkipped = 0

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

    /// Zoom detail: the host streams area `generation` (ViewportApplied).
    public func setArea(_ area: ZoomDetail.Area, generation: UInt8) {
        lock.withLock { areas[generation] = area }
    }

    /// Zoom detail: `generation` is about to name a new area; whatever it named 255 asks
    /// ago must not place its frames.
    public func removeArea(_ generation: UInt8) {
        lock.withLock { _ = areas.removeValue(forKey: generation) }
    }

    /// Zoom detail state from the session: offered by the host, and an area asked for.
    public func setZoomDetail(offered: Bool, expectingArea: Bool) {
        lock.withLock {
            markersPossible = offered
            self.expectingArea = expectingArea
        }
    }

    /// Zoom detail over (whole display again, or a new session): forget the areas.
    public func clearAreas() {
        lock.withLock {
            areas.removeAll()
            if areaFrame != nil { areaFrame = nil; areaDirty = true }
        }
        requestDraw()
    }

    // MARK: RTCVideoRenderer (called on WebRTC's decode thread)

    /// Sizes are reported from `renderFrame`, which knows whole frames from an area's.
    public func setSize(_ size: CGSize) {}

    public func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        let size = CGSize(width: CGFloat(frame.width), height: CGFloat(frame.height))
        lock.lock()
        let kind = classify(frame)
        switch kind {
        case .whole:
            latest = frame
            frameDirty = true
            wholeSize = size
            if areaFrame != nil { areaFrame = nil; areaDirty = true }
        case .area(let a, let g):
            areaFrame = (frame, a, g)
            areaDirty = true
        case .skip:
            framesSkipped += 1
        }
        lock.unlock()
        if case .skip = kind { return }
        if case .whole = kind {
            DispatchQueue.main.async {
                if self.videoSize != size {
                    self.videoSize = size
                    self.onVideoSize?(size)
                }
            }
        }
        requestDraw()
    }

    enum FrameKind: Equatable {
        case whole
        case area(ZoomDetail.Area, UInt8)
        case skip
    }

    /// Whole display, a known area, or skip (lock held). Without areas every frame is a
    /// whole one, as before zoom detail. With areas, a frame the size of an area's frame
    /// is that area only if its marker says so; whole frames have another size.
    private func classify(_ frame: RTCVideoFrame) -> FrameKind {
        guard markersPossible || !areas.isEmpty else { return .whole }
        return Self.classify(width: Int(frame.width), height: Int(frame.height), marker: Self.marker(of: frame),
                             areas: areas, wholeShape: expectingArea ? wholeSize : nil)
    }

    /// `wholeShape`: while an area is asked for, an unmarked frame of another shape is
    /// skipped (it could be an area's frame whose marker didn't survive).
    static func classify(width: Int, height: Int, marker: UInt8?, areas: [UInt8: ZoomDetail.Area], wholeShape: CGSize? = nil) -> FrameKind {
        func isFrame(of a: ZoomDetail.Area) -> Bool { width == a.width && height == a.height + ViewportMarker.stripRows }
        if let g = marker {
            // A marked frame is never the whole display; unknown yet: skipped.
            guard let a = areas[g], isFrame(of: a) else { return .skip }
            return .area(a, g)
        }
        if areas.values.contains(where: isFrame) { return .skip }
        if let w = wholeShape, w.width > 0, w.height > 0, height > 0 {
            let shape = CGFloat(width) / CGFloat(height), was = w.width / w.height
            if abs(shape / was - 1) > 0.01 { return .skip }
        }
        return .whole
    }

    private static func marker(of frame: RTCVideoFrame) -> UInt8? {
        if let cv = frame.buffer as? RTCCVPixelBuffer { return ViewportMarker.read(cv.pixelBuffer) }
        let b = frame.buffer.toI420()
        return ViewportMarker.read(luma: b.dataY, stride: Int(b.strideY), width: Int(b.width), height: Int(b.height))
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
        let area = areaFrame
        let areaChanged = areaDirty
        areaDirty = false
        let t = quadTransform
        lock.unlock()

        if dirty, let frame { fullLayer = upload(frame) ?? fullLayer }
        if areaChanged {
            areaLayer = area.flatMap { upload($0.frame) }
            drawnArea = areaLayer == nil ? nil : area?.area
        }
        guard let queue, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }
        encode(cmd, pass: pass, transform: t)
        cmd.present(drawable)
        cmd.commit()
        if (dirty && frame != nil) || (areaChanged && area != nil) {
            framesDrawn += 1
            onFrame?()
        }
        if areaChanged, let area, drawnArea != nil { onAreaFrame?(area.generation) }
        if dirty, frame != nil, area == nil { onWholeFrame?() }
    }

    private func encode(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor, transform t: (Float, Float, Float, Float)) {
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let full = fullLayer { draw(full, enc, transform: t, uv: (1, 1, 0, 0)) }
        // The area over the whole frame (which shows around it, a little older).
        if let layer = areaLayer, let area = drawnArea {
            let a = Self.areaTransform(t, area.rect)
            // Up to the middle of the last row of the area: never into the marker strip.
            let v = Float((Double(area.height) - 0.5) / Double(area.height + ViewportMarker.stripRows))
            draw(layer, enc, transform: a, uv: (1, v, 0, 0))
        }
        enc.endEncoding()
    }

    private func draw(_ layer: Layer, _ enc: MTLRenderCommandEncoder, transform t: (Float, Float, Float, Float), uv: (Float, Float, Float, Float)) {
        guard let pipeline = layer.isNV12 ? nv12Pipeline : i420Pipeline else { return }
        enc.setRenderPipelineState(pipeline)
        var u: [Float] = [t.0, t.1, t.2, t.3]
        enc.setVertexBytes(&u, length: MemoryLayout<Float>.size * 4, index: 0)
        var w: [Float] = [uv.0, uv.1, uv.2, uv.3]
        enc.setVertexBytes(&w, length: MemoryLayout<Float>.size * 4, index: 1)
        for (i, tex) in layer.textures.enumerated() { enc.setFragmentTexture(tex, index: i) }
        var range: UInt32 = layer.videoRange ? 1 : 0
        enc.setFragmentBytes(&range, length: 4, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    /// The quad transform for `area` (normalized, origin top-left) inside the whole
    /// picture's transform `t` (scaleX, scaleY, offsetX, offsetY; NDC, y up).
    static func areaTransform(_ t: (Float, Float, Float, Float), _ area: CGRect) -> (Float, Float, Float, Float) {
        let w = Float(area.width), h = Float(area.height)
        let mx = Float(area.midX), my = Float(area.midY)
        return (t.0 * w, t.1 * h, t.2 + t.0 * (2 * mx - 1), t.3 - t.1 * (2 * my - 1))
    }

    var pipelinesReady: Bool { nv12Pipeline != nil && i420Pipeline != nil }

    /// Test hook: draw the latest frame into an offscreen BGRA texture and read it back.
    func renderOffscreen(width: Int, height: Int) -> [UInt8]? {
        guard let device, let queue else { return nil }
        lock.lock()
        let frame = latest
        lock.unlock()
        if let frame { fullLayer = upload(frame) ?? fullLayer }
        lock.lock()
        let area = areaFrame
        lock.unlock()
        areaLayer = area.flatMap { upload($0.frame) }
        drawnArea = areaLayer == nil ? nil : area?.area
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

    private func upload(_ frame: RTCVideoFrame) -> Layer? {
        guard let device, let cache = textureCache else { return nil }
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
            guard let y = tex(0, .r8Unorm), let uv = tex(1, .rg8Unorm) else { return nil }
            return Layer(textures: [y, uv], isNV12: true, videoRange: fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        }
        return uploadI420(frame.buffer.toI420(), device: device)
    }

    private func uploadI420(_ b: RTCI420BufferProtocol, device: MTLDevice) -> Layer? {
        func tex(_ data: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ stride: Int32) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
            d.usage = .shaderRead
            let t = device.makeTexture(descriptor: d)
            t?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: Int(stride))
            return t
        }
        let w = Int(b.width), h = Int(b.height), cw = Int(b.chromaWidth), ch = Int(b.chromaHeight)
        guard let y = tex(b.dataY, w, h, b.strideY), let u = tex(b.dataU, cw, ch, b.strideU), let v = tex(b.dataV, cw, ch, b.strideV) else { return nil }
        return Layer(textures: [y, u, v], isNV12: false, videoRange: true)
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
    vertex VOut fh_vertex(uint vid [[vertex_id]], constant float4 &t [[buffer(0)]], constant float4 &w [[buffer(1)]]) {
        float2 p[4] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(1,1) };
        float2 uv[4] = { float2(0,1), float2(1,1), float2(0,0), float2(1,0) };
        VOut o;
        o.pos = float4(p[vid].x * t.x + t.z, p[vid].y * t.y + t.w, 0, 1);
        o.uv = uv[vid] * w.xy + w.zw;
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
