import AppKit
import CoreImage
import ScenkaCore

/// Draws a single scene on a single display.
protocol SceneRenderer: AnyObject {
    var view: NSView { get }
    /// Called once the first frame is on screen (that is when the crossfade starts).
    var onReady: (() -> Void)? { get set }
    func start()
    func setPaused(_ paused: Bool)
    func setMaxFPS(_ fps: Int)
    func stop()
    /// A picture of the current frame (tests, thumbnails, the system wallpaper).
    func snapshot(_ completion: @escaping (CGImage?) -> Void)
    /// Blur on the scene's own layers, for scenes a blur on a parent layer cannot
    /// reach: with a filter above an AVPlayerLayer the window server draws nothing
    /// in the whole window. `false`: the scene leaves the blur to `SceneHost`.
    func setBlur(_ radius: CGFloat) -> Bool
}

extension SceneRenderer {
    func setBlur(_ radius: CGFloat) -> Bool { false }
}

/// A Gaussian blur for a layer's `filters`, or nothing for radius 0.
func blurFilters(_ radius: CGFloat) -> [CIFilter]? {
    guard radius > 0, let blur = CIFilter(name: "CIGaussianBlur") else { return nil }
    blur.setValue(radius, forKey: kCIInputRadiusKey)
    return [blur]
}

/// The still picture shown while a video loads, in a layer of its own so it can
/// be blurred without blurring the video above it.
func makeStillLayer(_ image: NSImage?, fit: SceneFit) -> CALayer {
    let layer = CALayer()
    layer.contents = image
    layer.contentsGravity = fit.mode == .fill ? .resizeAspectFill : .resizeAspect
    layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
    return layer
}

enum RendererError: Error, CustomStringConvertible {
    case missingEntry(String)
    case metalUnavailable
    case shader(String)
    case unsupported(String)

    var description: String {
        switch self {
        case .missingEntry(let id): return "scena \(id) nie ma pliku wejściowego (entry)"
        case .metalUnavailable: return "Metal jest niedostępny"
        case .shader(let message): return "błąd shadera: \(message)"
        case .unsupported(let what): return "nieobsługiwane: \(what)"
        }
    }
}

enum RendererFactory {
    static func make(_ pkg: ScenePackage, selection: SceneSelection, fps: Int) throws -> SceneRenderer {
        switch pkg.manifest.kind {
        case .metal:
            let values = pkg.resolvedValues(presetID: selection.presetID, overrides: selection.overrides)
            return try MetalSceneRenderer(pkg: pkg, values: values, fps: fps)
        case .web:
            let values = pkg.explicitValues(presetID: selection.presetID, overrides: selection.overrides)
            return try WebSceneRenderer(pkg: pkg, values: values)
        case .video:
            let fit = pkg.manifest.fit ?? SceneFit()
            if pkg.manifest.source?.type == "aerial" {
                return try aerial(pkg, selection: selection, fit: fit)
            }
            guard let url = pkg.entryURL else { throw RendererError.missingEntry(pkg.id) }
            return VideoSceneRenderer(url: url, fit: fit, muted: !(pkg.manifest.audio ?? false))
        case .stream:
            guard let page = pkg.manifest.url else { throw RendererError.missingEntry(pkg.id) }
            let still = pkg.manifest.thumbnail.map { pkg.url(for: $0) }
            let live = pkg.manifest.isLiveStream
            return StreamRenderer(page: page, placeholder: still, fit: pkg.manifest.fit ?? SceneFit(), live: live,
                                  sceneID: pkg.id, cache: !live && (pkg.manifest.stream?.cache ?? true))
        }
    }

    /// An Apple aerial: plays from disk, or shows its still picture while it downloads.
    private static func aerial(_ pkg: ScenePackage, selection: SceneSelection, fit: SceneFit) throws -> SceneRenderer {
        let values = pkg.resolvedValues(presetID: selection.presetID, overrides: selection.overrides)
        guard let shot = values["asset"]?.queryString, !shot.isEmpty else { throw RendererError.missingEntry(pkg.id) }
        let store = AerialStore.shared
        if let file = store.localFile(shot) {
            return VideoSceneRenderer(url: file, fit: fit, muted: true)
        }
        let fallback = values["url"].flatMap { URL(string: $0.queryString) }
        return PendingVideoRenderer(placeholder: store.thumbnail(shot), fit: fit) { done in
            store.fetch(shot, fallbackURL: fallback, completion: done)
        }
    }
}
