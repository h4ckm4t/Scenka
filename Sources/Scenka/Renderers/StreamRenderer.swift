import AppKit
import ScenkaCore

/// A scene played from the network (`kind: stream`). Live: YouTube Live,
/// webcams, anything yt-dlp resolves to HLS, or a direct `.m3u8` address.
/// Not live (`stream.live = false`): a whole ordinary video in a loop; its copy
/// on disk (StreamCache) plays when there is one, and once the copy finishes
/// during streaming, the next loop starts from the file.
/// Shows the scene's still picture until the video plays. Stream addresses
/// expire after a few hours, so it fetches a fresh one every few hours (live)
/// and whenever playback breaks.
final class StreamRenderer: NSObject, SceneRenderer {
    private let container = VideoContainerView()
    var view: NSView { container }
    var onReady: (() -> Void)?

    private let page: String
    private let live: Bool
    private let sceneID: String
    private let cache: Bool
    private var fromDisk = false
    private let fit: SceneFit
    private let placeholder: NSImage?
    private var inner: VideoSceneRenderer?
    /// The still picture under the video, blurred with it.
    private var still = CALayer()
    private var blurRadius: CGFloat = 0
    private var paused = false
    private var stopped = false
    private var resolving = false
    private var failures = 0
    private var refreshTimer: Timer?
    private var pausedAt: Date?

    init(page: String, placeholder: URL?, fit: SceneFit, live: Bool = true, sceneID: String = "", cache: Bool = false) {
        self.page = page
        self.live = live
        self.sceneID = sceneID
        self.cache = cache
        self.fit = fit
        self.placeholder = placeholder.flatMap { NSImage(contentsOf: $0) }
        super.init()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.layer?.masksToBounds = true
        still = makeStillLayer(self.placeholder, fit: fit)
        container.layer?.addSublayer(still)
        container.onLayout = { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.still.frame = self.container.bounds
            CATransaction.commit()
        }
    }

    func start() {
        onReady?()
        if !live, let file = StreamCache.file(for: sceneID) {
            playFromDisk(file)
            return
        }
        resolve()
        if live {
            // Addresses from YouTube last about six hours.
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { [weak self] _ in
                self?.resolve()
            }
        } else if cache {
            let id = sceneID, page = self.page, height = Self.tallestDisplayPixels
            MainActor.assumeIsolated { StreamCache.shared.ensure(id: id, page: page, maxHeight: height) }
        }
    }

    private static var tallestDisplayPixels: Int {
        Int(NSScreen.screens.map { $0.frame.height * $0.backingScaleFactor }.max() ?? 2160)
    }

    /// The copy on disk loops like any video file (no network, no gap).
    private func playFromDisk(_ file: URL) {
        fromDisk = true
        refreshTimer?.invalidate()
        refreshTimer = nil
        let id = sceneID
        MainActor.assumeIsolated { StreamCache.shared.touch(id) }
        show(VideoSceneRenderer(url: file, fit: fit, muted: true))
        Log.render.info("Film z sieci: gram kopię z dysku \(file.lastPathComponent, privacy: .public)")
    }

    /// The streamed video ended: the next loop comes from disk once the copy is there.
    private func loopEnded() -> Bool {
        guard !live, !stopped, let file = StreamCache.file(for: sceneID) else { return false }
        playFromDisk(file)
        return true
    }

    private func resolve() {
        guard !stopped, !resolving, !fromDisk else { return }
        resolving = true
        let page = self.page, live = self.live
        Task { @MainActor [weak self] in
            do {
                let url = try await StreamResolver.resolve(page, live: live)
                guard let self, !self.stopped else { return }
                self.resolving = false
                self.failures = 0
                self.attach(url)
            } catch {
                guard let self, !self.stopped else { return }
                self.resolving = false
                Log.render.error("\(live ? "Transmisja" : "Film z sieci", privacy: .public) \(page, privacy: .private): \(error.localizedDescription, privacy: .public)")
                self.retryLater()
            }
        }
    }

    private func retryLater() {
        failures += 1
        let delay = min(300, 15 * pow(2, Double(min(failures - 1, 5))))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.resolve() }
    }

    private func attach(_ url: URL) {
        let video = VideoSceneRenderer(url: url, fit: fit, muted: true, live: live, remote: !live)
        video.onFailure = { [weak self, weak video] in
            guard let self, let video, video === self.inner else { return }
            self.retryLater()
        }
        video.onLoopEnd = { [weak self] in self?.loopEnded() ?? false }
        show(video)
        Log.render.info("\(self.live ? "Transmisja" : "Film z sieci", privacy: .public): odtwarzam \(url.host ?? "", privacy: .public)")
    }

    /// The new video fades in over the old one, which then goes away.
    private func show(_ video: VideoSceneRenderer) {
        let old = inner
        inner = video
        let view = video.view
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        view.alphaValue = 0
        container.addSubview(view)
        _ = video.setBlur(blurRadius)
        video.onReady = { [weak view, weak old] in
            DispatchQueue.main.async {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 1.2
                    view?.animator().alphaValue = 1
                }, completionHandler: {
                    old?.stop()
                    old?.view.removeFromSuperview()
                })
            }
        }
        video.start()
        if paused { video.setPaused(true) }
    }

    func setPaused(_ paused: Bool) {
        guard paused != self.paused else { return }
        self.paused = paused
        if paused {
            pausedAt = Date()
            inner?.setPaused(true)
        } else {
            // After a long pause the old address may be dead: start afresh.
            if let pausedAt, Date().timeIntervalSince(pausedAt) > 600, !fromDisk {
                if !live, let file = StreamCache.file(for: sceneID) {
                    playFromDisk(file)
                } else {
                    resolve()
                }
            }
            pausedAt = nil
            inner?.setPaused(false)
        }
    }

    func setMaxFPS(_ fps: Int) {}

    func stop() {
        stopped = true
        refreshTimer?.invalidate()
        refreshTimer = nil
        inner?.stop()
    }

    func setBlur(_ radius: CGFloat) -> Bool {
        blurRadius = radius
        still.filters = blurFilters(radius)
        _ = inner?.setBlur(radius)
        return true
    }

    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        if let inner {
            inner.snapshot { [placeholder] image in
                completion(image ?? placeholder?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        } else {
            completion(placeholder?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }
}
