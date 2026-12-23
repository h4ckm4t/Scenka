import AppKit
import AVFoundation
import ScenkaCore

/// Container view that lays out its video layers again whenever its size changes.
final class VideoContainerView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Plays a `kind: video` scene: a gapless loop (AVPlayerLooper) decoded in
/// hardware and drawn by AVPlayerLayer, with no extra per-frame work in the app.
/// With `live` it plays an HLS stream instead (no loop, back to the live edge
/// after a pause, `onFailure` when the stream breaks). With `remote` it plays a
/// whole video from the network in a loop (`onLoopEnd` may take over at the end).
/// `fill`: fill the screen, crop position set by `anchorX/anchorY`.
/// `fitBlur`: the whole frame on a blurred, enlarged copy of the same video (one decode, two layers).
final class VideoSceneRenderer: NSObject, SceneRenderer {
    private let container = VideoContainerView()
    var view: NSView { container }
    var onReady: (() -> Void)?

    private let url: URL
    private let fit: SceneFit
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private let playerLayer = AVPlayerLayer()
    private var backdropLayer: AVPlayerLayer?
    private var blurRadius: CGFloat = 0
    private var videoSize: CGSize?
    private var readyObservation: NSKeyValueObservation?
    private var paused = false
    private var reportedReady = false
    private let live: Bool
    private let remote: Bool
    private var liveItem: AVPlayerItem?
    private var liveOutput: AVPlayerItemVideoOutput?
    private var itemObservations: [NSKeyValueObservation] = []
    private var failureTokens: [NSObjectProtocol] = []
    /// Live and remote: the stream failed or stopped; the owner fetches a fresh address.
    var onFailure: (() -> Void)?
    /// Remote only: the video reached its end. Returning `true` means the owner
    /// takes over (e.g. switches to the copy on disk); otherwise it starts again.
    var onLoopEnd: (() -> Bool)?

    private var streaming: Bool { live || remote }
    private var label: String { live ? "Transmisja" : "Film z sieci" }

    init(url: URL, fit: SceneFit, muted: Bool, live: Bool = false, remote: Bool = false) {
        self.url = url
        self.fit = fit
        self.live = live
        self.remote = remote
        super.init()

        player.isMuted = muted
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false

        container.wantsLayer = true
        container.layerUsesCoreImageFilters = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.layer?.masksToBounds = true

        if fit.mode == .fitBlur {
            let backdrop = AVPlayerLayer()
            backdrop.player = player
            backdrop.videoGravity = .resize
            if let blur = CIFilter(name: "CIGaussianBlur") {
                blur.setValue(36, forKey: kCIInputRadiusKey)
                backdrop.filters = [blur]
            }
            backdrop.opacity = 0.85
            container.layer?.addSublayer(backdrop)
            backdropLayer = backdrop
        }
        playerLayer.player = player
        playerLayer.videoGravity = .resize
        container.layer?.addSublayer(playerLayer)
        container.onLayout = { [weak self] in self?.layoutLayers() }

        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { self?.reportReady() }
        }
    }

    func setBlur(_ radius: CGFloat) -> Bool {
        blurRadius = radius
        playerLayer.filters = blurFilters(radius)
        if let backdropLayer {
            // The blurred sides stay at least as soft as the picture between them.
            backdropLayer.filters = blurFilters(max(36, radius))
        }
        return true
    }

    func start() {
        if streaming {
            startStreaming()
            return
        }
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        looper = AVPlayerLooper(player: player, templateItem: item)
        Task { @MainActor [weak self] in
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return }
            let rect = CGRect(origin: .zero, size: size).applying(transform)
            guard let self else { return }
            self.videoSize = CGSize(width: abs(rect.width), height: abs(rect.height))
            Log.render.info("Wideo: \(self.url.lastPathComponent, privacy: .public) \(Int(abs(rect.width)), privacy: .public)×\(Int(abs(rect.height)), privacy: .public), dopasowanie \(self.fit.mode.rawValue, privacy: .public)")
            self.layoutLayers()
        }
        layoutLayers()
        if !paused { player.play() }
    }

    func setPaused(_ newValue: Bool) {
        guard newValue != paused else { return }
        paused = newValue
        if newValue {
            player.pause()
        } else {
            if live, let item = liveItem, let range = item.seekableTimeRanges.last?.timeRangeValue {
                item.seek(to: range.end, completionHandler: nil)   // back to "now"
            }
            player.play()
        }
    }

    private func startStreaming() {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = live ? 8 : 20
        let label = self.label
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        liveItem = item
        liveOutput = output
        itemObservations = [
            item.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
                let size = item.presentationSize
                DispatchQueue.main.async {
                    guard let self, size.width > 0, size.height > 0, size != self.videoSize else { return }
                    self.videoSize = size
                    Log.render.info("\(label, privacy: .public): \(Int(size.width), privacy: .public)×\(Int(size.height), privacy: .public), dopasowanie \(self.fit.mode.rawValue, privacy: .public)")
                    self.layoutLayers()
                }
            },
            item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                DispatchQueue.main.async {
                    Log.render.error("\(label, privacy: .public): \(item.error?.localizedDescription ?? "błąd", privacy: .public)")
                    self?.onFailure?()
                }
            },
        ]
        let center = NotificationCenter.default
        for name in [AVPlayerItem.failedToPlayToEndTimeNotification, AVPlayerItem.didPlayToEndTimeNotification] {
            failureTokens.append(center.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                guard let self else { return }
                if self.remote, name == AVPlayerItem.didPlayToEndTimeNotification {
                    // The end of an ordinary video: loop, unless the owner switches to the file on disk.
                    if self.onLoopEnd?() == true { return }
                    item.seek(to: .zero) { [weak self] _ in
                        guard let self, !self.paused else { return }
                        self.player.play()
                    }
                    return
                }
                Log.render.error("\(label, privacy: .public): przerwane")
                self.onFailure?()
            })
        }
        player.automaticallyWaitsToMinimizeStalling = true
        player.insert(item, after: nil)
        layoutLayers()
        if !paused { player.play() }
    }

    func setMaxFPS(_ fps: Int) {}

    func stop() {
        for token in failureTokens { NotificationCenter.default.removeObserver(token) }
        failureTokens = []
        itemObservations = []
        onFailure = nil
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        readyObservation = nil
    }

    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        if streaming {
            guard let item = liveItem, let output = liveOutput,
                  let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) else {
                completion(nil)
                return
            }
            let image = CIImage(cvPixelBuffer: buffer)
            completion(CIContext().createCGImage(image, from: image.extent))
            return
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = player.currentTime()
        generator.generateCGImageAsynchronously(for: time.isValid ? time : .zero) { image, _, _ in
            DispatchQueue.main.async { completion(image) }
        }
    }

    private func reportReady() {
        guard !reportedReady else { return }
        reportedReady = true
        onReady?()
    }

    private func layoutLayers() {
        let bounds = container.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let size = videoSize, size.width > 0, size.height > 0 else {
            playerLayer.frame = bounds
            backdropLayer?.frame = bounds
            return
        }
        switch fit.mode {
        case .fill:
            playerLayer.frame = VideoSceneRenderer.fillRect(video: size, in: bounds, anchorX: fit.anchorX, anchorY: fit.anchorY)
        case .fitBlur:
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            let fitted = CGSize(width: size.width * scale, height: size.height * scale)
            playerLayer.frame = CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                                       width: fitted.width, height: fitted.height)
            // Slightly larger than the screen so the blurred edges never show.
            let enlarged = bounds.insetBy(dx: -bounds.width * 0.06, dy: -bounds.height * 0.06)
            backdropLayer?.frame = VideoSceneRenderer.fillRect(video: size, in: enlarged, anchorX: 0.5, anchorY: 0.5)
        }
    }

    /// Frame that fills `bounds`; `anchorY` 0 = top of the frame, 1 = bottom (Core Animation coordinates are y-up).
    static func fillRect(video size: CGSize, in bounds: CGRect, anchorX: Double, anchorY: Double) -> CGRect {
        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let filled = CGSize(width: size.width * scale, height: size.height * scale)
        let x = bounds.minX + (bounds.width - filled.width) * CGFloat(anchorX)
        let y = bounds.minY + (bounds.height - filled.height) * CGFloat(1 - anchorY)
        return CGRect(x: x, y: y, width: filled.width, height: filled.height)
    }
}
