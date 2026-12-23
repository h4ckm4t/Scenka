import AppKit
import ScenkaCore

/// One display: the desktop window plus the scene renderer playing on it.
/// Changing the scene is a crossfade: the new one fades in over the old one,
/// with no black flash.
final class DisplayController {
    let displayUUID: String
    private(set) var screen: NSScreen
    let window: DesktopWindow
    /// Clock, date and weather, always above the scene.
    let overlay: OverlayView

    private(set) var renderer: SceneRenderer?
    /// The current scene's view with its dimming and blur.
    private var host: SceneHost?
    private(set) var selection: SceneSelection?
    private(set) var sceneTitle: String?
    /// What is on screen now: a changed manifest (fit, parameters) reloads the scene.
    private var shownManifest: SceneManifest?
    private var outgoing: [(renderer: SceneRenderer, host: SceneHost)] = []
    private var occlusionToken: NSObjectProtocol?

    /// Whether any part of the desktop on this display is visible (no full-screen app on top, etc.).
    private(set) var isVisible = true
    var onVisibilityChange: (() -> Void)?

    init(screen: NSScreen) {
        self.screen = screen
        self.displayUUID = screen.displayUUID
        self.window = DesktopWindow(screen: screen)
        self.overlay = OverlayView(screen: screen)
        if let content = window.contentView {
            overlay.frame = content.bounds
            content.addSubview(overlay)
        }
        let overlay = self.overlay
        MainActor.assumeIsolated { OverlayCenter.shared.register(overlay) }
        window.orderFrontRegardless()

        occlusionToken = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in self?.readOcclusion() }
        // The system computes occlusion asynchronously, and when nothing changes
        // it sends no notification: read the real state shortly after start.
        for delay in [0.5, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.readOcclusion() }
        }
    }

    private func readOcclusion() {
        let visible = window.occlusionState.contains(.visible)
        guard visible != isVisible else { return }
        isVisible = visible
        Log.engine.info("Monitor \(self.screen.localizedName, privacy: .public): \(visible ? "widoczny" : "zasłonięty", privacy: .public)")
        onVisibilityChange?()
    }

    var name: String { screen.localizedName }

    func update(screen: NSScreen) {
        self.screen = screen
        window.setFrame(screen.frame, display: true)
        overlay.update(screen: screen)
    }

    /// Shows a scene. Unless `force` is set, does nothing when the same scene with the same settings is already playing.
    func show(_ pkg: ScenePackage, selection: SceneSelection, effects: SceneEffects, paused: Bool, fps: Int, force: Bool = false) {
        if !force, selection == self.selection, renderer != nil, shownManifest == pkg.manifest {
            applyEffects(effects)
            return
        }
        guard let content = window.contentView else { return }

        let next: SceneRenderer
        do {
            next = try RendererFactory.make(pkg, selection: selection, fps: fps)
        } catch {
            Log.render.error("Nie da się uruchomić sceny \(pkg.id, privacy: .public): \(String(describing: error), privacy: .public)")
            return
        }

        self.selection = selection
        self.sceneTitle = pkg.title
        self.shownManifest = pkg.manifest
        if let old = renderer, let oldHost = host { outgoing.append((old, oldHost)) }
        renderer = next

        let view = next.view
        view.wantsLayer = true
        let host = SceneHost(frame: content.bounds, renderer: next)
        host.apply(effects)
        host.alphaValue = 0
        self.host = host
        content.addSubview(host)
        // The new scene goes on top of the old one; the overlay stays above both.
        content.addSubview(overlay, positioned: .above, relativeTo: nil)
        overlay.apply(sceneLook: OverlayLook.suggested(
            by: pkg, values: pkg.resolvedValues(presetID: selection.presetID, overrides: selection.overrides)))

        var revealed = false
        let reveal = { [weak self, weak next, weak host] in
            guard let self, let next, let host, !revealed, self.renderer === next else { return }
            revealed = true
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.8
                host.animator().alphaValue = 1
            }, completionHandler: { [weak self] in
                self?.retireOutgoing()
            })
        }
        next.onReady = { DispatchQueue.main.async { reveal() } }
        // If the scene never reports its first frame, show it anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { reveal() }

        next.setMaxFPS(fps)
        next.start()
        next.setPaused(paused)
        Log.engine.info("Monitor \(self.name, privacy: .public): \(pkg.id, privacy: .public) [\(selection.presetID ?? "-", privacy: .public)]")
    }

    func setPaused(_ paused: Bool) {
        renderer?.setPaused(paused)
    }

    /// Dimming and blur of the scene on screen (the new values right away).
    func applyEffects(_ effects: SceneEffects) {
        guard let host, host.effects != effects.clamped else { return }
        host.apply(effects)
    }

    func setFPS(_ fps: Int) {
        renderer?.setMaxFPS(fps)
    }

    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        guard let renderer else { completion(nil); return }
        renderer.snapshot(completion)
    }

    /// Test aid: the scene with the overlay drawn on it, as the desktop shows them
    /// (without the icons and windows above).
    func desktopSnapshot(_ completion: @escaping (CGImage?) -> Void) {
        snapshot { [weak self] image in
            guard let self, let image else { completion(image); return }
            completion(self.drawOverlay(on: image))
        }
    }

    private func drawOverlay(on scene: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: scene.width, height: scene.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(scene, in: CGRect(x: 0, y: 0, width: scene.width, height: scene.height))
        if !overlay.isHidden, let layer = overlay.layer, overlay.bounds.width > 0 {
            let scale = CGFloat(scene.width) / overlay.bounds.width
            context.scaleBy(x: scale, y: scale)
            layer.render(in: context)
        }
        return context.makeImage()
    }

    func close() {
        if let occlusionToken { NotificationCenter.default.removeObserver(occlusionToken) }
        renderer?.stop()
        renderer = nil
        host?.removeFromSuperview()
        host = nil
        retireOutgoing()
        window.orderOut(nil)
        window.close()
    }

    private func retireOutgoing() {
        for old in outgoing {
            old.renderer.stop()
            old.host.removeFromSuperview()
        }
        outgoing.removeAll()
    }
}
