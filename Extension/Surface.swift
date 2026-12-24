import AVFoundation
import QuartzCore

/// All surfaces, touched only on `queue`.
enum Surfaces {
    static let queue = DispatchQueue(label: "local.scenka.wallpaper.surfaces", qos: .userInitiated)
    nonisolated(unsafe) static var byID: [UUID: Surface] = [:]

    static func applyPlaybackToAll() {
        queue.async { for surface in byID.values { surface.applyPlayback() } }
    }

    static func refreshAll() {
        queue.async {
            for surface in byID.values { surface.refreshIfChanged() }
        }
    }
}

/// One surface: our layers in a remote CAContext that WallpaperAgent shows on
/// one display (desktop, lock screen, screen saver or the settings preview).
///
/// Layers: a blurred still behind a letterboxed video ("whole frame" mode) and
/// the video itself. Both exist before the context is hosted and live as long
/// as the surface, because layers added later are not composited.
final class Surface {
    let context: CAContext
    private let root = CALayer()
    private let backdrop = AVSampleBufferDisplayLayer()
    private let video = LoopingVideo()
    private(set) var size: CGSize
    private(set) var scale: CGFloat
    let isPreview: Bool
    private(set) var itemID: String?
    private(set) var item: WallpaperItem?
    private var still: CGImage?
    private var contentSize = CGSize(width: 16, height: 9)
    /// `default` (desktop), `locked`, `idle` (screen saver)…
    var mode = "default"
    var suspended = false
    private var teardown: DispatchWorkItem?

    init?(size: CGSize, scale: CGFloat, displayID: UInt32?, isPreview: Bool) {
        let raw: Any? = displayID.map { CAContext.remoteContext(withOptions: ["displayId": $0]) } ?? CAContext.remoteContext()
        guard let context = raw as? CAContext, context.contextId != 0 else { return nil }
        self.context = context
        self.size = size
        self.scale = scale
        self.isPreview = isPreview

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = CGRect(origin: .zero, size: size)
        root.contentsScale = scale
        root.backgroundColor = CGColor(gray: 0, alpha: 1)
        root.masksToBounds = true
        backdrop.videoGravity = .resizeAspectFill
        backdrop.frame = root.bounds
        backdrop.contentsScale = scale
        LoopingVideo.disallowCompositingBeforeFirstFrame(backdrop)
        video.layer.frame = root.bounds
        video.layer.contentsScale = scale
        root.addSublayer(backdrop)
        root.addSublayer(video.layer)
        context.layer = root
        CATransaction.commit()
        CATransaction.flush()

        video.onSize = { [weak self] size in
            Surfaces.queue.async {
                guard let self, size.width > 0, size.height > 0 else { return }
                self.contentSize = size
                self.layout()
            }
        }
    }

    /// Shows a wallpaper: its still picture at once, then the looping video.
    func show(_ item: WallpaperItem?) {
        self.item = item
        itemID = item?.id
        still = item.flatMap { WallpaperLibrary.shared.stillImage(for: $0) }
        if let still { contentSize = CGSize(width: still.width, height: still.height) }
        extLog("Powierzchnia (\(item?.fit.mode ?? "-")):", private: item?.title ?? "brak tapety")

        backdrop.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        if item?.fit.mode == "fitBlur", let still, let sample = StillFrames.sample(from: still, blurred: true) {
            backdrop.sampleBufferRenderer.enqueue(sample)
        }
        layout()
        video.load(url: item?.videoURL, still: still)
        SnapshotRefresh.shown(item)
    }

    /// After the list changed: same id, new contents (e.g. "Jak na pulpicie").
    func refreshIfChanged() {
        guard let itemID, let fresh = WallpaperLibrary.shared.items.first(where: { $0.id == itemID }), fresh != item else { return }
        show(fresh)
        applyPlayback()
    }

    func resize(_ newSize: CGSize, scale newScale: CGFloat) {
        guard newSize != size || newScale != scale, newSize.width > 0, newSize.height > 0 else { return }
        size = newSize
        scale = newScale
        layout()
    }

    /// Fill: the video covers the screen, cropped at the chosen position.
    /// Whole frame: the video fits inside, over the blurred still.
    private func layout() {
        let fit = item?.fit ?? WallpaperItem.Fit()
        let w = contentSize.width, h = contentSize.height
        var frame = CGRect(origin: .zero, size: size)
        if w > 0, h > 0 {
            if fit.mode == "fitBlur" {
                let s = min(size.width / w, size.height / h)
                frame = CGRect(x: (size.width - w * s) / 2, y: (size.height - h * s) / 2, width: w * s, height: h * s)
            } else {
                let s = max(size.width / w, size.height / h)
                // anchorY 0 = top; layer coordinates grow upwards.
                frame = CGRect(x: (size.width - w * s) * fit.anchorX, y: (size.height - h * s) * (1 - fit.anchorY),
                               width: w * s, height: h * s)
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = CGRect(origin: .zero, size: size)
        root.contentsScale = scale
        backdrop.frame = root.bounds
        backdrop.contentsScale = scale
        video.layer.frame = frame.integral
        video.layer.contentsScale = scale
        CATransaction.commit()
        CATransaction.flush()
    }

    /// Plays unless the surface is suspended, or it is the desktop while the
    /// Scenka app draws its own scene over it (no point decoding twice).
    func applyPlayback() {
        let covered = mode == "default" && !isPreview && DesktopCover.shared.isCovered
        video.setPlaying(!suspended && !covered)
    }

    func cancelTeardown() {
        teardown?.cancel()
        teardown = nil
    }

    func scheduleTeardown(after seconds: Double, then remove: @escaping () -> Void) {
        cancelTeardown()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.video.stop()
            CATransaction.begin()
            self.context.layer = nil
            CATransaction.commit()
            CATransaction.flush()
            // WallpaperAgent keeps the layer tree in the render server until the
            // context is invalidated explicitly (Phosphene).
            let invalidate = NSSelectorFromString("invalidate")
            if self.context.responds(to: invalidate) { self.context.perform(invalidate) }
            remove()
            extLog("Powierzchnia zamknięta:", private: self.item?.title ?? "-")
        }
        teardown = work
        Surfaces.queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// A still of what is on screen, for the lock screen and transitions.
    func snapshot(_ completion: @escaping (AnyObject?) -> Void) {
        let pixelSize = CGSize(width: size.width * scale, height: size.height * scale)
        let fit = item?.fit ?? WallpaperItem.Fit()
        let fallback = SendableBox(value: still)
        nonisolated(unsafe) let done = completion
        video.currentFrame { image in
            let source = image ?? fallback.value
            done(source.flatMap { SnapshotRenderer.payload(from: $0, pixelSize: pixelSize, fit: fit) })
        }
    }
}
