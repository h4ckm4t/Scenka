import AppKit
import MetalKit
import MetalPerformanceShaders
import ScenkaCore

enum MetalContext {
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    static let queue: MTLCommandQueue? = device?.makeCommandQueue()
}

/// MTKView whose drawable size follows the view and `renderScale`
/// (a fraction of the backing resolution).
final class SceneMTKView: MTKView {
    var renderScale: CGFloat = 1 { didSet { updateDrawableSize() } }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    func updateDrawableSize() {
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let scale = backing * renderScale
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()),
                          height: max(1, (bounds.height * scale).rounded()))
        if drawableSize != size { drawableSize = size }
    }
}

/// Code prepended to every scene shader: the uniform layout, the full-screen
/// vertex shader, the bloom composite and handy functions.
enum MetalShaderPrelude {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float time;         // seconds since the scene started (pauses excluded)
        float frame;
        float pxPerPt;      // pixels of the current pass per screen point
        float glyphCount;
        float2 resolution;  // pass size in pixels
        float2 atlasGrid;   // columns and rows in the glyph atlas
        float2 mouse;       // cursor, 0..1 of the pass, origin top left (smoothed)
        float cellAspect;
        float atlasCellPx;
        float4 pointer;     // x: cursor presence 0..1 (0 when off the desktop or idle), yzw: unused
        float4 params[16];  // scene parameters, available as PARAM_<key>
    };

    struct VSOut {
        float4 position [[position]];
    };

    vertex VSOut scenka_vertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        VSOut o;
        o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    struct CompositeUniforms { float2 size; float strength; float pad; };

    fragment float4 scenka_composite(VSOut in [[stage_in]],
                                     constant CompositeUniforms& cu [[buffer(0)]],
                                     texture2d<float> bloom [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 uv = in.position.xy / cu.size;
        return float4(bloom.sample(s, uv).rgb * cu.strength, 0.0);
    }

    // The cursor in pixels of the current pass (with u.pointer.x: how much it counts).
    static inline float2 scenka_mouse_px(constant Uniforms& u) { return u.mouse * u.resolution; }

    static inline float scenka_hash12(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    """
}

/// Renders a `kind: metal` scene: compiles its MSL at runtime, provides the
/// glyph atlas and bloom (low-res pass + Gaussian blur from MPS + additive composite).
final class MetalSceneRenderer: NSObject, SceneRenderer, MTKViewDelegate {
    private static let uniformFloats = 16 + 16 * 4
    private static let paramsOffset = 16

    private let pkg: ScenePackage
    private let values: [String: ParamValue]
    private let mtkView: SceneMTKView
    var view: NSView { mtkView }
    var onReady: (() -> Void)?

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var scenePipeline: MTLRenderPipelineState?
    private var bloomPipeline: MTLRenderPipelineState?
    private var compositePipeline: MTLRenderPipelineState?
    private var atlas: GlyphAtlas?
    private var fallbackTexture: MTLTexture?
    private var bloomSource: MTLTexture?
    private var bloomBlurred: MTLTexture?
    private var blur: MPSImageGaussianBlur?
    private var uniforms = [Float](repeating: 0, count: MetalSceneRenderer.uniformFloats)

    private let bloomStrength: Float
    private let bloomDownsample: Int
    private let cellAspect: Float

    private var clockStart = CACurrentMediaTime()
    private var pausedAt: CFTimeInterval?
    private var pausedTotal: CFTimeInterval = 0
    private var frameIndex = 0
    private var reportedReady = false
    private var paused = false
    private var stopped = false
    private var requestedFPS: Int

    /// The cursor as the scene sees it: smoothed position (0..1, top left) and presence.
    private var pointerPosition = SIMD2<Float>(0.5, 0.5)
    private var pointerPresence: Float = 0
    private var lastPointerUpdate: CFTimeInterval = 0
    /// Test aid: a fixed cursor for `renderImage` (x, y, presence).
    var testPointer: SIMD3<Float>?

    init(pkg: ScenePackage, values: [String: ParamValue], fps: Int) throws {
        guard let device = MetalContext.device, let queue = MetalContext.queue else {
            throw RendererError.metalUnavailable
        }
        self.pkg = pkg
        self.values = values
        self.device = device
        self.queue = queue
        self.requestedFPS = fps

        let options = pkg.manifest.metal
        let bloom = options?.bloom
        let strength = bloom?.strengthParam.flatMap { values[$0]?.doubleValue } ?? bloom?.strength ?? 0
        bloomStrength = Float(strength)
        bloomDownsample = max(2, bloom?.downsample ?? 4)
        cellAspect = Float(options?.glyphAtlas?.cellAspect ?? 0.62)
        mtkView = SceneMTKView(frame: NSRect(x: 0, y: 0, width: 640, height: 360), device: device)
        super.init()

        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.framebufferOnly = true
        mtkView.autoResizeDrawable = false
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = true
        mtkView.renderScale = CGFloat(pkg.manifest.renderScale ?? 1)
        mtkView.delegate = self
        applyFPS()

        try buildPipelines()
        if let atlasOptions = options?.glyphAtlas {
            let set = atlasOptions.setParam.flatMap { values[$0]?.queryString } ?? "katakana"
            let custom = atlasOptions.customParam.flatMap { values[$0]?.queryString } ?? ""
            atlas = GlyphAtlas.make(device: device, queue: queue,
                                    glyphs: GlyphSets.glyphs(set: set, custom: custom),
                                    fontName: atlasOptions.font, aspect: CGFloat(cellAspect))
        }
        fallbackTexture = makeFallbackTexture()
        if bloomStrength > 0.001, MPSSupportsMTLDevice(device) {
            let gaussian = MPSImageGaussianBlur(device: device, sigma: Float(bloom?.sigma ?? 6))
            gaussian.edgeMode = .clamp
            blur = gaussian
        }
        writeParams()
    }

    // MARK: - SceneRenderer

    func start() {
        clockStart = CACurrentMediaTime()
        mtkView.updateDrawableSize()
        mtkView.isPaused = paused
        if paused { mtkView.draw() }
    }

    func setPaused(_ newValue: Bool) {
        guard newValue != paused else { return }
        paused = newValue
        if newValue {
            pausedAt = CACurrentMediaTime()
            mtkView.isPaused = true
            if !reportedReady { mtkView.draw() }
        } else {
            if let pausedAt { pausedTotal += CACurrentMediaTime() - pausedAt }
            pausedAt = nil
            mtkView.isPaused = false
        }
    }

    func setMaxFPS(_ fps: Int) {
        requestedFPS = fps
        applyFPS()
    }

    func stop() {
        stopped = true
        mtkView.isPaused = true
        mtkView.delegate = nil
    }

    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        let size = mtkView.drawableSize
        let width = Int(size.width), height = Int(size.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .managed
        guard width > 0, height > 0,
              let texture = device.makeTexture(descriptor: descriptor),
              let buffer = queue.makeCommandBuffer() else { completion(nil); return }
        encodeFrame(buffer, target: texture, pointHeight: mtkView.bounds.height)
        if let blit = buffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        buffer.addCompletedHandler { _ in
            let image = MetalSceneRenderer.makeImage(from: texture)
            DispatchQueue.main.async { completion(image) }
        }
        buffer.commit()
    }

    /// One frame at `time` seconds drawn off screen, as if on a screen `pointHeight`
    /// points tall (glyph sizes are in points). The scene is a function of time, so
    /// thumbnails and baked loops need no window and do not touch the desktop.
    func renderImage(time: Double, width: Int, height: Int, pointHeight: CGFloat) -> CGImage? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .managed
        guard width > 0, height > 0,
              let texture = device.makeTexture(descriptor: descriptor),
              let buffer = queue.makeCommandBuffer() else { return nil }
        encodeFrame(buffer, target: texture, pointHeight: pointHeight, time: Float(time))
        if let blit = buffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        buffer.commit()
        buffer.waitUntilCompleted()
        return MetalSceneRenderer.makeImage(from: texture)
    }

    /// Draws the frame at `time` into a texture the caller owns (e.g. a video
    /// frame's pixel buffer) and calls `completed` when the GPU is done.
    func encode(time: Double, into target: MTLTexture, pointHeight: CGFloat, completed: @escaping () -> Void) -> Bool {
        guard let buffer = queue.makeCommandBuffer() else { return false }
        encodeFrame(buffer, target: target, pointHeight: pointHeight, time: Float(time))
        buffer.addCompletedHandler { _ in completed() }
        buffer.commit()
        return true
    }

    var metalDevice: MTLDevice { device }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !stopped, let drawable = view.currentDrawable, let buffer = queue.makeCommandBuffer() else { return }
        updatePointer()
        encodeFrame(buffer, target: drawable.texture, pointHeight: view.bounds.height, live: true)
        buffer.present(drawable)
        if !reportedReady {
            reportedReady = true
            buffer.addCompletedHandler { [weak self] _ in
                DispatchQueue.main.async { self?.onReady?() }
            }
        }
        buffer.commit()
        frameIndex += 1
    }

    // MARK: - Rendering

    private var sceneTime: Float {
        let now = pausedAt ?? CACurrentMediaTime()
        let elapsed = now - clockStart - pausedTotal
        return Float(elapsed.truncatingRemainder(dividingBy: 65_536))
    }

    /// One frame into `target` (a drawable or a snapshot texture).
    /// Follows the cursor: eases towards it, fades in over the desktop, out elsewhere.
    private func updatePointer() {
        let now = CACurrentMediaTime()
        let dt = Float(min(0.1, max(0, now - lastPointerUpdate)))
        lastPointerUpdate = now
        var target: Float = 0
        if let sample = CursorTracker.shared.sample(), let window = mtkView.window {
            let local = mtkView.convert(window.convertPoint(fromScreen: sample.location), from: nil)
            let bounds = mtkView.bounds
            let position = SIMD2<Float>(Float(local.x / max(1, bounds.width)), Float(1 - local.y / max(1, bounds.height)))
            let inside = position.x >= 0 && position.x <= 1 && position.y >= 0 && position.y <= 1
            if pointerPresence < 0.01 {
                pointerPosition = position
            } else {
                pointerPosition += (position - pointerPosition) * (1 - exp(-dt * 14))
            }
            target = sample.active && inside ? 1 : 0
        }
        let rate: Float = target > pointerPresence ? 6 : 1.5
        pointerPresence += (target - pointerPresence) * (1 - exp(-dt * rate))
        if pointerPresence < 0.001 { pointerPresence = 0 }
    }

    private func encodeFrame(_ buffer: MTLCommandBuffer, target: MTLTexture, pointHeight: CGFloat, time fixedTime: Float? = nil, live: Bool = false) {
        guard let scenePipeline else { return }
        let width = target.width, height = target.height
        let pxPerPt = Float(CGFloat(height) / max(1, pointHeight))
        let time = fixedTime ?? sceneTime
        let atlasTexture = atlas?.texture ?? fallbackTexture
        let byteCount = uniforms.count * MemoryLayout<Float>.stride

        var bloomReady = false
        if bloomStrength > 0.001, let blur, let bloomPipeline {
            let bw = max(1, width / bloomDownsample), bh = max(1, height / bloomDownsample)
            ensureBloomTextures(width: bw, height: bh)
            if let source = bloomSource, let blurred = bloomBlurred {
                writeFrameUniforms(time: time, width: bw, height: bh, pxPerPt: pxPerPt / Float(bloomDownsample), live: live)
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = source
                pass.colorAttachments[0].loadAction = .dontCare
                pass.colorAttachments[0].storeAction = .store
                if let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) {
                    encoder.setRenderPipelineState(bloomPipeline)
                    encoder.setFragmentBytes(&uniforms, length: byteCount, index: 0)
                    encoder.setFragmentTexture(atlasTexture, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    encoder.endEncoding()
                }
                blur.encode(commandBuffer: buffer, sourceTexture: source, destinationTexture: blurred)
                bloomReady = true
            }
        }

        writeFrameUniforms(time: time, width: width, height: height, pxPerPt: pxPerPt, live: live)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(scenePipeline)
        encoder.setFragmentBytes(&uniforms, length: byteCount, index: 0)
        encoder.setFragmentTexture(atlasTexture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if bloomReady, let compositePipeline, let blurred = bloomBlurred {
            var composite: [Float] = [Float(width), Float(height), bloomStrength, 0]
            encoder.setRenderPipelineState(compositePipeline)
            encoder.setFragmentBytes(&composite, length: composite.count * MemoryLayout<Float>.stride, index: 0)
            encoder.setFragmentTexture(blurred, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
    }

    /// `live`: a frame for the screen, with the cursor. Recordings, thumbnails and
    /// snapshots never show it.
    private func writeFrameUniforms(time: Float, width: Int, height: Int, pxPerPt: Float, live: Bool) {
        uniforms[0] = time
        uniforms[1] = Float(frameIndex)
        uniforms[2] = pxPerPt
        uniforms[3] = Float(atlas?.count ?? 1)
        uniforms[4] = Float(width)
        uniforms[5] = Float(height)
        uniforms[6] = Float(atlas?.columns ?? 1)
        uniforms[7] = Float(atlas?.rows ?? 1)
        var pointer = live ? SIMD3<Float>(pointerPosition.x, pointerPosition.y, pointerPresence) : SIMD3<Float>(0.5, 0.5, 0)
        if let testPointer { pointer = testPointer }
        uniforms[8] = pointer.x
        uniforms[9] = pointer.y
        uniforms[10] = cellAspect
        uniforms[11] = Float(atlas?.cellPx ?? 64)
        uniforms[12] = pointer.z
        uniforms[13] = 0
        uniforms[14] = 0
        uniforms[15] = 0
    }

    /// Scene parameters → `params[i]` (colour as rgb, choice as an index, the rest as x).
    private func writeParams() {
        for (index, param) in (pkg.manifest.params ?? []).prefix(16).enumerated() {
            let base = Self.paramsOffset + index * 4
            let value = values[param.key] ?? param.default
            var vector: (Float, Float, Float, Float) = (0, 0, 0, 0)
            switch param.type {
            case .color:
                let rgb = MetalSceneRenderer.parseColor(value?.queryString ?? "#ffffff")
                vector = (rgb.0, rgb.1, rgb.2, 1)
            case .choice:
                let index = param.options?.firstIndex(of: value?.queryString ?? "") ?? 0
                vector = (Float(index), 0, 0, 0)
            case .string:
                vector = (0, 0, 0, 0)
            default:
                vector = (Float(value?.doubleValue ?? 0), 0, 0, 0)
            }
            uniforms[base] = vector.0
            uniforms[base + 1] = vector.1
            uniforms[base + 2] = vector.2
            uniforms[base + 3] = vector.3
        }
    }

    private func buildPipelines() throws {
        guard let entry = pkg.entryURL else { throw RendererError.missingEntry(pkg.id) }
        let body: String
        do { body = try String(contentsOf: entry, encoding: .utf8) } catch { throw RendererError.missingEntry(pkg.id) }

        var defines = ""
        for (index, param) in (pkg.manifest.params ?? []).prefix(16).enumerated() {
            let name = String(String.UnicodeScalarView(param.key.unicodeScalars.filter {
                CharacterSet.alphanumerics.contains($0) || $0 == "_"
            }))
            defines += "#define PARAM_\(name) (u.params[\(index)])\n"
        }
        let source = MetalShaderPrelude.source + defines + "#line 1 \"\(entry.lastPathComponent)\"\n" + body

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: source, options: nil)
        } catch {
            throw RendererError.shader(String(describing: error))
        }
        guard let vertex = library.makeFunction(name: "scenka_vertex"),
              let fragment = library.makeFunction(name: "scene_main"),
              let composite = library.makeFunction(name: "scenka_composite") else {
            throw RendererError.shader("brak funkcji scene_main")
        }

        func pipeline(_ function: MTLFunction, _ format: MTLPixelFormat, additive: Bool) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = function
            descriptor.colorAttachments[0].pixelFormat = format
            if additive, let attachment = descriptor.colorAttachments[0] {
                attachment.isBlendingEnabled = true
                attachment.rgbBlendOperation = .add
                attachment.alphaBlendOperation = .add
                attachment.sourceRGBBlendFactor = .one
                attachment.destinationRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .zero
                attachment.destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        scenePipeline = try pipeline(fragment, .bgra8Unorm, additive: false)
        bloomPipeline = try pipeline(fragment, .rgba16Float, additive: false)
        compositePipeline = try pipeline(composite, .bgra8Unorm, additive: true)
    }

    private func applyFPS() {
        let sceneMax = pkg.manifest.fps ?? 60
        mtkView.preferredFramesPerSecond = max(1, min(requestedFPS, sceneMax))
    }

    private func ensureBloomTextures(width: Int, height: Int) {
        if let source = bloomSource, source.width == width, source.height == height { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        bloomSource = device.makeTexture(descriptor: descriptor)
        bloomBlurred = device.makeTexture(descriptor: descriptor)
    }

    private func makeFallbackTexture() -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        var white: UInt8 = 255
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 1)
        return texture
    }

    static func parseColor(_ text: String) -> (Float, Float, Float) {
        var hex = text.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return (1, 1, 1) }
        return (Float((value >> 16) & 0xff) / 255, Float((value >> 8) & 0xff) / 255, Float(value & 0xff) / 255)
    }

    static func makeImage(from texture: MTLTexture) -> CGImage? {
        let width = texture.width, height = texture.height, rowBytes = width * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * height)
        texture.getBytes(&bytes, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
