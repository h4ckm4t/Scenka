import AppKit
import ScenkaCore

/// A live stream (`kind: stream`): YouTube Live, webcams, anything yt-dlp
/// resolves to HLS, or a direct `.m3u8` address. Shows the scene's still
/// picture until the stream plays. Stream addresses expire after a few hours,
/// so it fetches a fresh one every few hours and whenever playback breaks.
final class StreamRenderer: NSObject, SceneRenderer {
    private let container = NSView()
    var view: NSView { container }
    var onReady: (() -> Void)?

    private let page: String
    private let fit: SceneFit
    private let placeholder: NSImage?
    private var inner: VideoSceneRenderer?
    private var paused = false
    private var stopped = false
    private var resolving = false
    private var failures = 0
    private var refreshTimer: Timer?
    private var pausedAt: Date?

    init(page: String, placeholder: URL?, fit: SceneFit) {
        self.page = page
        self.fit = fit
        self.placeholder = placeholder.flatMap { NSImage(contentsOf: $0) }
        super.init()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.layer?.contents = self.placeholder
        container.layer?.contentsGravity = fit.mode == .fill ? .resizeAspectFill : .resizeAspect
        container.layer?.masksToBounds = true
    }

    func start() {
        onReady?()
        resolve()
        // Addresses from YouTube last about six hours.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { [weak self] _ in
            self?.resolve()
        }
    }

    private func resolve() {
        guard !stopped, !resolving else { return }
        resolving = true
        let page = self.page
        Task { @MainActor [weak self] in
            do {
                let url = try await StreamResolver.resolve(page)
                guard let self, !self.stopped else { return }
                self.resolving = false
                self.failures = 0
                self.attach(url)
            } catch {
                guard let self, !self.stopped else { return }
                self.resolving = false
                Log.render.error("Transmisja \(page, privacy: .public): \(error.localizedDescription, privacy: .public)")
                self.retryLater()
            }
        }
    }

    private func retryLater() {
        failures += 1
        let delay = min(300, 15 * pow(2, Double(min(failures - 1, 5))))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.resolve() }
    }

    /// The new stream fades in over the old one, which then goes away.
    private func attach(_ url: URL) {
        let video = VideoSceneRenderer(url: url, fit: fit, muted: true, live: true)
        let old = inner
        inner = video
        let view = video.view
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        view.alphaValue = 0
        container.addSubview(view)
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
        video.onFailure = { [weak self, weak video] in
            guard let self, let video, video === self.inner else { return }
            self.retryLater()
        }
        video.start()
        if paused { video.setPaused(true) }
        Log.render.info("Transmisja: odtwarzam \(url.host ?? "", privacy: .public)")
    }

    func setPaused(_ paused: Bool) {
        guard paused != self.paused else { return }
        self.paused = paused
        if paused {
            pausedAt = Date()
            inner?.setPaused(true)
        } else {
            // After a long pause the old address may be dead: start afresh.
            if let pausedAt, Date().timeIntervalSince(pausedAt) > 600 {
                resolve()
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
