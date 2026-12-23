import AppKit
import AVFoundation
import ImageIO
import ScenkaCore

/// Pictures of scenes for the library and the menu. Videos and Apple films
/// have a still on disk; scenes drawn in code are rendered once, off screen,
/// and kept in `Cache/Thumbnails` (a changed scene gets a new picture).
@MainActor
final class SceneThumbnails {
    static let shared = SceneThumbnails()

    enum Source: Hashable {
        /// A picture file: a video scene's thumbnail, an Apple still.
        case file(URL)
        /// A frame from a video file that has no thumbnail.
        case videoFrame(URL)
        /// A scene drawn in code (Metal, web), rendered off screen.
        case render(sceneID: String, presetID: String?)
    }

    static var folder: URL { Paths.cache.appendingPathComponent("Thumbnails", isDirectory: true) }

    weak var library: SceneLibrary?
    private let memory = NSCache<NSString, NSImage>()
    private var waiting: [Source: [(NSImage?) -> Void]] = [:]
    private var renderQueue: [Source] = []
    private var rendering = false

    /// Calls `completion` on the main thread with the picture (or nil).
    func image(_ source: Source, completion: @escaping (NSImage?) -> Void) {
        let key = cacheKey(source) as NSString
        if let image = memory.object(forKey: key) {
            completion(image)
            return
        }
        if waiting[source] != nil {
            waiting[source]?.append(completion)
            return
        }
        waiting[source] = [completion]
        switch source {
        case .file(let url):
            decodeLater(url, for: source)
        case .videoFrame(let video):
            let target = Self.folder.appendingPathComponent("frame-\(Self.stableHash(cacheKey(source))).jpg")
            if FileManager.default.fileExists(atPath: target.path) {
                decodeLater(target, for: source)
                return
            }
            Task { [weak self] in
                let ok = await Self.writeFrame(of: video, to: target)
                guard let self else { return }
                if ok { self.decodeLater(target, for: source) } else { self.finish(source, nil) }
            }
        case .render(let sceneID, let presetID):
            guard let pkg = library?.scene(id: sceneID) else {
                finish(source, nil)
                return
            }
            let file = renderedFile(pkg, presetID: presetID)
            if FileManager.default.fileExists(atPath: file.path) {
                decodeLater(file, for: source)
            } else {
                renderQueue.append(source)
                pump()
            }
        }
    }

    /// The rendered picture of a code scene, if it was already made (for the menu).
    func renderedFileIfReady(sceneID: String, presetID: String?) -> URL? {
        guard let pkg = library?.scene(id: sceneID) else { return nil }
        let file = renderedFile(pkg, presetID: presetID)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    // MARK: - Small pictures for menu items

    private var menuImages: [String: NSImage] = [:]

    /// A 48×27 pt picture with rounded corners, cropped to fill.
    func menuImage(_ url: URL?) -> NSImage? {
        guard let url else { return nil }
        let key = cacheKey(.file(url))
        if let image = menuImages[key] { return image }
        guard let cg = Self.decodeCG(url, maxPixel: 160) else { return nil }
        let size = NSSize(width: 48, height: 27)
        let image = NSImage(size: size, flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let scale = max(rect.width / w, rect.height / h)
            let drawn = CGRect(x: (rect.width - w * scale) / 2, y: (rect.height - h * scale) / 2,
                               width: w * scale, height: h * scale)
            NSGraphicsContext.current?.cgContext.draw(cg, in: drawn)
            return true
        }
        menuImages[key] = image
        return image
    }

    // MARK: - Work

    private func decodeLater(_ url: URL, for source: Source) {
        Task.detached(priority: .utility) { [weak self] in
            let image = Self.decodeCG(url, maxPixel: 720).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            await MainActor.run { self?.finish(source, image) }
        }
    }

    private func finish(_ source: Source, _ image: NSImage?) {
        if let image { memory.setObject(image, forKey: cacheKey(source) as NSString) }
        for completion in waiting.removeValue(forKey: source) ?? [] { completion(image) }
    }

    /// One rendering at a time: web scenes each need their own WebKit page for a few seconds.
    private func pump() {
        guard !rendering, !renderQueue.isEmpty else { return }
        let source = renderQueue.removeFirst()
        guard case .render(let sceneID, let presetID) = source, let pkg = library?.scene(id: sceneID) else {
            finish(source, nil)
            pump()
            return
        }
        rendering = true
        let file = renderedFile(pkg, presetID: presetID)
        let started = CACurrentMediaTime()
        let done: (CGImage?) -> Void = { [weak self] cg in
            guard let self else { return }
            self.rendering = false
            if let cg, Self.writeJPEG(cg, to: file, maxPixel: 960) {
                Log.render.info("Miniatura \(pkg.id, privacy: .public)/\(presetID ?? "-", privacy: .public): \(Int((CACurrentMediaTime() - started) * 1000), privacy: .public) ms")
                self.decodeLater(file, for: source)
            } else {
                Log.render.error("Miniatura \(pkg.id, privacy: .public)/\(presetID ?? "-", privacy: .public) nieudana")
                self.finish(source, nil)
            }
            self.pump()
        }
        let preset = presetID ?? pkg.defaultPresetID
        switch pkg.manifest.kind {
        case .metal:
            let values = pkg.resolvedValues(presetID: preset, overrides: nil)
            guard let renderer = try? MetalSceneRenderer(pkg: pkg, values: values, fps: 30) else {
                done(nil)
                return
            }
            // 18 s in: the rain has filled the screen.
            let image = renderer.renderImage(time: 18, width: 960, height: 540, pointHeight: 1080)
            renderer.stop()
            done(image)
        case .web:
            let values = pkg.explicitValues(presetID: preset, overrides: nil)
            OffscreenWebCapture.capture(pkg, values: values, completion: done)
        default:
            done(nil)
        }
    }

    // MARK: - Files and keys

    private func renderedFile(_ pkg: ScenePackage, presetID: String?) -> URL {
        let preset = presetID ?? pkg.defaultPresetID ?? "default"
        return Self.folder.appendingPathComponent("render-\(pkg.id)-\(preset)-\(Self.stableHash(Self.fingerprint(pkg))).jpg")
    }

    /// What a picture or recording of the scene depends on: its manifest and the
    /// contents of its entry file (not the date: installing a new copy of the
    /// app re-dates every bundled file without changing the scene).
    nonisolated static func fingerprint(_ pkg: ScenePackage) -> String {
        var fingerprint = "v1|"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(pkg.manifest), let text = String(data: data, encoding: .utf8) { fingerprint += text }
        if let entry = pkg.entryURL, let data = try? Data(contentsOf: entry, options: .mappedIfSafe), data.count < 4_000_000 {
            fingerprint += "|" + stableHash(data)
        }
        return fingerprint
    }

    private func cacheKey(_ source: Source) -> String {
        switch source {
        case .file(let url), .videoFrame(let url):
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return "\(url.path)|\(date?.timeIntervalSince1970 ?? 0)"
        case .render(let sceneID, let presetID):
            return "render|\(sceneID)|\(presetID ?? "")"
        }
    }

    /// FNV-1a: the same text gives the same name in every run (unlike `hashValue`).
    nonisolated static func stableHash(_ text: String) -> String {
        stableHash(Data(text.utf8))
    }

    nonisolated static func stableHash(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    nonisolated static func decodeCG(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @discardableResult
    nonisolated static func writeJPEG(_ image: CGImage, to url: URL, maxPixel: Int) -> Bool {
        var picture = image
        let longest = max(image.width, image.height)
        if longest > maxPixel {
            let scale = Double(maxPixel) / Double(longest)
            let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
            if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                if let scaled = ctx.makeImage() { picture = scaled }
            }
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// A frame from a third into the video.
    nonisolated static func writeFrame(of video: URL, to target: URL) async -> Bool {
        let asset = AVURLAsset(url: video)
        guard let duration = try? await asset.load(.duration) else { return false }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        let time = CMTime(seconds: max(0, duration.seconds * 0.3), preferredTimescale: 600)
        guard let image = try? await generator.image(at: time).image else { return false }
        return writeJPEG(image, to: target, maxPixel: 960)
    }
}

/// Renders a web scene for a few seconds in a window hidden under Scenka's own
/// desktop window, then grabs its canvas. WebKit's occlusion detection is off
/// for scene pages, so the page draws although nobody can see it.
@MainActor
enum OffscreenWebCapture {
    static func capture(_ pkg: ScenePackage, values: [String: ParamValue], completion: @escaping (CGImage?) -> Void) {
        guard let renderer = try? WebSceneRenderer(pkg: pkg, values: values) else {
            completion(nil)
            return
        }
        let size = NSSize(width: 960, height: 540)
        let window = HiddenRenderWindow(size: size)
        guard let content = window.contentView else {
            completion(nil)
            return
        }
        renderer.view.frame = content.bounds
        renderer.view.autoresizingMask = [.width, .height]
        content.addSubview(renderer.view)
        window.orderFrontRegardless()

        var finished = false
        let finish: (CGImage?) -> Void = { image in
            guard !finished else { return }
            finished = true
            renderer.onReady = nil
            renderer.stop()
            renderer.view.removeFromSuperview()
            window.orderOut(nil)
            window.close()
            completion(image)
        }
        renderer.onReady = {
            // Give the rain a few seconds to fill the screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard !finished else { return }
                renderer.snapshot { image in finish(image) }
            }
        }
        renderer.setMaxFPS(30)
        renderer.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { finish(nil) }
    }
}

/// A borderless window one level under Scenka's desktop windows: on screen for
/// WebKit, but covered by the wallpaper itself.
final class HiddenRenderWindow: NSWindow {
    init(size: NSSize) {
        let origin = (NSScreen.main ?? NSScreen.screens.first)?.frame.origin ?? .zero
        super.init(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        hasShadow = false
        animationBehavior = .none
        backgroundColor = .black
        contentView = NSView(frame: NSRect(origin: .zero, size: size))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
