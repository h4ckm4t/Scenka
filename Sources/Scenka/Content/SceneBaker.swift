import AppKit
import AVFoundation
import CoreVideo
import Metal
import ScenkaCore

/// Records scenes drawn in Metal (Matrix, Soft Motion) into seamless video
/// loops, because the wallpaper extension that draws the lock screen and the
/// screen saver plays video files only. A scene is a function of time, so the
/// frames are rendered off screen as fast as the GPU and the hardware HEVC
/// encoder go (no window, nothing visible), and the last seconds cross-fade
/// into the first ones.
@MainActor
final class SceneBaker {
    static let shared = SceneBaker()
    /// Posted on the main thread when a recording starts, progresses or ends.
    nonisolated static let changed = Notification.Name("local.scenka.bake-changed")

    static var folder: URL { Paths.appSupport.appendingPathComponent("Baked", isDirectory: true) }

    struct Job: Hashable {
        let sceneID: String
        let presetID: String
    }

    enum State: Hashable {
        case none, queued, recording(Double), ready
    }

    struct Loop {
        let video: URL
        let still: URL?
    }

    /// Output size and the screen height in points (glyph sizes are in points).
    struct Geometry: Hashable {
        let width: Int
        let height: Int
        let pointHeight: CGFloat
    }

    nonisolated static let loopLength = 30.0
    nonisolated static let fadeLength = 2.0
    nonisolated static let fps = 30
    /// Scene time where the recording starts: past any intro, the rain is full.
    nonisolated static let timeOffset = 60.0
    /// Loops kept on disk (one per scene and preset); the least recently made go
    /// first. Enough for every preset of the animations Scenka ships (11 today).
    static let keep = 24

    weak var library: SceneLibrary?
    private var queue: [Job] = []
    private var running: Job?
    private var progress: [Job: Double] = [:]
    private var lastNotice = 0.0

    func state(_ job: Job) -> State {
        if let fraction = progress[job] { return running == job ? .recording(fraction) : .queued }
        return loop(job) == nil ? .none : .ready
    }

    /// The finished loop for the current screen, if there is one.
    func loop(_ job: Job) -> Loop? {
        guard let pkg = library?.scene(id: job.sceneID) else { return nil }
        let video = file(pkg, job, Self.geometry())
        guard FileManager.default.fileExists(atPath: video.path) else { return nil }
        let still = video.deletingPathExtension().appendingPathExtension("jpg")
        return Loop(video: video, still: FileManager.default.fileExists(atPath: still.path) ? still : nil)
    }

    nonisolated static func canRecord(_ pkg: ScenePackage) -> Bool { pkg.manifest.kind == .metal }

    /// Every preset of every animation drawn in Metal: what the lock screen and
    /// the screen saver can offer once recorded.
    func allJobs() -> [Job] {
        guard let library else { return [] }
        return library.scenes.filter(Self.canRecord).flatMap { pkg -> [Job] in
            if pkg.presets.isEmpty { return [Job(sceneID: pkg.id, presetID: pkg.defaultPresetID ?? "default")] }
            return pkg.presets.map { Job(sceneID: pkg.id, presetID: $0.id) }
        }
    }

    /// Queues every animation that has no recording yet (one after another, in the background).
    func recordAll() {
        let missing = allJobs().filter { state($0) == .none }
        Log.render.info("Nagrywam wszystkie animacje: \(missing.count, privacy: .public)")
        missing.forEach(record)
    }

    func record(_ job: Job) {
        guard state(job) == .none, let pkg = library?.scene(id: job.sceneID), Self.canRecord(pkg) else { return }
        queue.append(job)
        progress[job] = 0
        notify(force: true)
        startNext()
    }

    // MARK: - Work

    private func startNext() {
        guard running == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        guard let pkg = library?.scene(id: job.sceneID), Self.canRecord(pkg) else {
            progress[job] = nil
            startNext()
            return
        }
        let values = pkg.resolvedValues(presetID: job.presetID, overrides: nil)
        guard let renderer = try? MetalSceneRenderer(pkg: pkg, values: values, fps: Self.fps) else {
            Log.render.error("Nagrywanie \(job.sceneID, privacy: .public): nie da się uruchomić sceny")
            progress[job] = nil
            startNext()
            return
        }
        let geometry = Self.geometry()
        let target = file(pkg, job, geometry)
        running = job
        let started = CACurrentMediaTime()
        Log.render.info("Nagrywam \(job.sceneID, privacy: .public)/\(job.presetID, privacy: .public) \(geometry.width, privacy: .public)×\(geometry.height, privacy: .public) na ekran blokady")
        let box = UncheckedBox(renderer)
        DispatchQueue.global(qos: .utility).async {
            let ok = SceneBaker.write(box.value, geometry: geometry, to: target) { fraction in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard SceneBaker.shared.running == job else { return }
                        SceneBaker.shared.progress[job] = fraction
                        SceneBaker.shared.notify(force: false)
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    box.value.stop()
                    SceneBaker.shared.finish(job, ok: ok, file: target, seconds: CACurrentMediaTime() - started)
                }
            }
        }
    }

    private func finish(_ job: Job, ok: Bool, file: URL, seconds: Double) {
        running = nil
        progress[job] = nil
        if ok {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
            Log.render.info("Nagrane \(job.sceneID, privacy: .public)/\(job.presetID, privacy: .public): \(size / 1_000_000, privacy: .public) MB w \(Int(seconds), privacy: .public) s")
            removeOldLoops()
        } else {
            Log.render.error("Nagrywanie \(job.sceneID, privacy: .public)/\(job.presetID, privacy: .public) nieudane")
        }
        notify(force: true)
        startNext()
    }

    private func notify(force: Bool) {
        let now = CACurrentMediaTime()
        guard force || now - lastNotice > 0.5 else { return }
        lastNotice = now
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// Keeps the newest loops; an older recording of a changed scene goes too.
    private func removeOldLoops() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let videos = files.filter { $0.pathExtension == "mov" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return a > b
            }
        var seen: Set<String> = []
        for (index, video) in videos.enumerated() {
            // "<scene>-<preset>-<fingerprint>.mov": one file per scene and preset.
            let key = video.deletingPathExtension().lastPathComponent.split(separator: "-").dropLast().joined(separator: "-")
            if index >= Self.keep || seen.contains(key) {
                try? fm.removeItem(at: video)
                try? fm.removeItem(at: video.deletingPathExtension().appendingPathExtension("jpg"))
            }
            seen.insert(key)
        }
    }

    private func file(_ pkg: ScenePackage, _ job: Job, _ geometry: Geometry) -> URL {
        let recipe = SceneThumbnails.fingerprint(pkg)
            + "|\(job.presetID)|\(geometry.width)x\(geometry.height)@\(geometry.pointHeight)"
            + "|\(Self.loopLength)|\(Self.fadeLength)|\(Self.fps)|\(Self.timeOffset)"
        return Self.folder.appendingPathComponent("\(job.sceneID)-\(job.presetID)-\(SceneThumbnails.stableHash(recipe)).mov")
    }

    /// The largest screen at its real pixel size, at most 5120 px wide
    /// (5K2K: the Dell's panel is 5120×2160, its scaled backing 7680×3240).
    static func geometry() -> Geometry {
        let screen = NSScreen.screens.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
        let scale = screen?.backingScaleFactor ?? 2
        var width = frame.width * scale, height = frame.height * scale
        let longest = max(width, height)
        if longest > 5120 {
            width *= 5120 / longest
            height *= 5120 / longest
        }
        func even(_ value: CGFloat) -> Int { max(2, Int(value.rounded()) & ~1) }
        return Geometry(width: even(width), height: even(height), pointHeight: frame.height)
    }

    // MARK: - Recording (background thread)

    /// Renders and encodes the loop; blocks until the file is written.
    nonisolated static func write(_ renderer: MetalSceneRenderer, geometry: Geometry, to target: URL,
                                  progress: @escaping (Double) -> Void) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".tmp-\(target.lastPathComponent)")
        try? fm.removeItem(at: temporary)
        let device = renderer.metalDevice
        guard let commandQueue = MetalContext.queue,
              let crossfade = CrossfadePass(device: device),
              let writer = try? AVAssetWriter(outputURL: temporary, fileType: .mov) else { return false }

        let w = geometry.width, h = geometry.height
        let bitrate = Int(Double(w * h * fps) * 0.045)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else {
            Log.render.error("Nagrywanie: \(writer.error?.localizedDescription ?? "-", privacy: .public)")
            return false
        }
        writer.startSession(atSourceTime: .zero)

        var textureCache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
        let scratch = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        scratch.usage = [.renderTarget, .shaderRead]
        scratch.storageMode = .private
        guard let textureCache, let early = device.makeTexture(descriptor: scratch),
              let late = device.makeTexture(descriptor: scratch) else { return false }

        let total = Int(loopLength * Double(fps))
        let fadeFrames = Int(fadeLength * Double(fps))
        var ok = true
        for index in 0..<total {
            while !input.isReadyForMoreMediaData && writer.status == .writing { usleep(1000) }
            guard writer.status == .writing, let pool = adaptor.pixelBufferPool else { ok = false; break }
            var pixelBuffer: CVPixelBuffer?
            var cvTexture: CVMetalTexture?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess, let pixelBuffer,
                  CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, pixelBuffer, nil, .bgra8Unorm, w, h, 0, &cvTexture) == kCVReturnSuccess,
                  let cvTexture, let frame = CVMetalTextureGetTexture(cvTexture) else { ok = false; break }

            let t = timeOffset + Double(index) / Double(fps)
            let done = DispatchSemaphore(value: 0)
            if index < fadeFrames {
                // The start of the loop fades in from where its end continues,
                // so the jump from the last frame to the first one is invisible.
                let x = Double(index) / Double(fadeFrames)
                let k = Float(x * x * (3 - 2 * x))
                _ = renderer.encode(time: t + loopLength, into: late, pointHeight: geometry.pointHeight) {}
                _ = renderer.encode(time: t, into: early, pointHeight: geometry.pointHeight) {}
                guard crossfade.encode(queue: commandQueue, from: late, to: early, amount: k, into: frame, completed: { done.signal() }) else { ok = false; break }
            } else {
                guard renderer.encode(time: t, into: frame, pointHeight: geometry.pointHeight, completed: { done.signal() }) else { ok = false; break }
            }
            done.wait()
            withExtendedLifetime(cvTexture) {}
            guard adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
                ok = false
                break
            }
            if index % 15 == 0 { progress(Double(index) / Double(total)) }
        }

        input.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        if ok {
            writer.finishWriting { finished.signal() }
        } else {
            writer.cancelWriting()
            finished.signal()
        }
        finished.wait()
        guard ok, writer.status == .completed else {
            Log.render.error("Nagrywanie: \(writer.error?.localizedDescription ?? "przerwane", privacy: .public)")
            try? fm.removeItem(at: temporary)
            return false
        }

        // The still for System Settings and the extension's first frame.
        let stillWidth = min(1920, w)
        let stillHeight = Int(Double(h) * Double(stillWidth) / Double(w))
        if let still = renderer.renderImage(time: timeOffset + 12, width: stillWidth, height: stillHeight, pointHeight: geometry.pointHeight) {
            SceneThumbnails.writeJPEG(still, to: target.deletingPathExtension().appendingPathExtension("jpg"), maxPixel: 1920)
        }
        try? fm.removeItem(at: target)
        do {
            try fm.moveItem(at: temporary, to: target)
        } catch {
            Log.render.error("Nagrywanie: \(error.localizedDescription, privacy: .public)")
            return false
        }
        progress(1)
        return true
    }
}

/// Mixes two frames: `amount` 0 gives `from`, 1 gives `to`.
final class CrossfadePass {
    private let pipeline: MTLRenderPipelineState

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Varyings { float4 position [[position]]; float2 uv; };
    vertex Varyings crossfadeVertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        Varyings out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(p.x, 1.0 - p.y);
        return out;
    }
    fragment float4 crossfadeFragment(Varyings in [[stage_in]],
                                      texture2d<float> from [[texture(0)]],
                                      texture2d<float> to [[texture(1)]],
                                      constant float &amount [[buffer(0)]]) {
        constexpr sampler s(filter::nearest, address::clamp_to_edge);
        return mix(from.sample(s, in.uv), to.sample(s, in.uv), amount);
    }
    """

    init?(device: MTLDevice) {
        guard let library = try? device.makeLibrary(source: Self.source, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "crossfadeVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "crossfadeFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.pipeline = pipeline
    }

    func encode(queue: MTLCommandQueue, from: MTLTexture, to: MTLTexture, amount: Float, into target: MTLTexture,
                completed: @escaping () -> Void) -> Bool {
        guard let buffer = queue.makeCommandBuffer() else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var k = amount
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(from, index: 0)
        encoder.setFragmentTexture(to, index: 1)
        encoder.setFragmentBytes(&k, length: MemoryLayout<Float>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.addCompletedHandler { _ in completed() }
        buffer.commit()
        return true
    }
}

/// Hands a main-thread object to the recording thread, which is its only user meanwhile.
final class UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
