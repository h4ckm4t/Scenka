import AppKit
import ScenkaCore

/// Shows a still picture while the video is being fetched (e.g. downloaded
/// from Apple's servers), then fades the video in over it.
final class PendingVideoRenderer: NSObject, SceneRenderer {
    private let container = VideoContainerView()
    var view: NSView { container }
    var onReady: (() -> Void)?

    private let fit: SceneFit
    private let placeholder: NSImage?
    private let fetch: (@escaping (URL?) -> Void) -> Void
    private var inner: VideoSceneRenderer?
    /// The still picture under the video, blurred with it.
    private var still = CALayer()
    private var blurRadius: CGFloat = 0
    private var paused = false
    private var maxFPS = 60
    private var stopped = false

    init(placeholder: URL?, fit: SceneFit, fetch: @escaping (@escaping (URL?) -> Void) -> Void) {
        self.fit = fit
        self.placeholder = placeholder.flatMap { NSImage(contentsOf: $0) }
        self.fetch = fetch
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
        fetch { [weak self] url in
            guard let self, !self.stopped else { return }
            guard let url else { return }
            self.attach(url)
        }
    }

    private func attach(_ url: URL) {
        let video = VideoSceneRenderer(url: url, fit: fit, muted: true)
        inner = video
        let view = video.view
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        view.alphaValue = 0
        container.addSubview(view)
        _ = video.setBlur(blurRadius)
        video.onReady = { [weak view] in
            DispatchQueue.main.async {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 1.2
                    view?.animator().alphaValue = 1
                }
            }
        }
        video.setMaxFPS(maxFPS)
        video.start()
        if paused { video.setPaused(true) }
    }

    func setPaused(_ paused: Bool) {
        self.paused = paused
        inner?.setPaused(paused)
    }

    func setMaxFPS(_ fps: Int) {
        maxFPS = fps
        inner?.setMaxFPS(fps)
    }

    func stop() {
        stopped = true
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
            inner.snapshot(completion)
        } else {
            completion(placeholder?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }
}
