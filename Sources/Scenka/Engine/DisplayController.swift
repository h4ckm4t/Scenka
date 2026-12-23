import AppKit
import ScenkaCore

/// One display: the desktop window plus the scene renderer playing on it.
/// Changing the scene is a crossfade: the new one fades in over the old one,
/// with no black flash.
final class DisplayController {
    let displayUUID: String
    private(set) var screen: NSScreen
    let window: DesktopWindow

    private(set) var renderer: SceneRenderer?
    private(set) var selection: SceneSelection?
    private(set) var sceneTitle: String?
    /// What is on screen now: a changed manifest (fit, parameters) reloads the scene.
    private var shownManifest: SceneManifest?
    private var outgoing: [SceneRenderer] = []
    private var occlusionToken: NSObjectProtocol?

    /// Whether any part of the desktop on this display is visible (no full-screen app on top, etc.).
    private(set) var isVisible = true
    var onVisibilityChange: (() -> Void)?

    init(screen: NSScreen) {
        self.screen = screen
        self.displayUUID = screen.displayUUID
        self.window = DesktopWindow(screen: screen)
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
    }

    /// Shows a scene. Unless `force` is set, does nothing when the same scene with the same settings is already playing.
    func show(_ pkg: ScenePackage, selection: SceneSelection, paused: Bool, fps: Int, force: Bool = false) {
        if !force, selection == self.selection, renderer != nil, shownManifest == pkg.manifest { return }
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
        if let old = renderer { outgoing.append(old) }
        renderer = next

        let view = next.view
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        view.alphaValue = 0
        content.addSubview(view)

        var revealed = false
        let reveal = { [weak self, weak next] in
            guard let self, let next, !revealed, self.renderer === next else { return }
            revealed = true
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.8
                next.view.animator().alphaValue = 1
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

    func setFPS(_ fps: Int) {
        renderer?.setMaxFPS(fps)
    }

    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        guard let renderer else { completion(nil); return }
        renderer.snapshot(completion)
    }

    func close() {
        if let occlusionToken { NotificationCenter.default.removeObserver(occlusionToken) }
        renderer?.stop()
        renderer = nil
        retireOutgoing()
        window.orderOut(nil)
        window.close()
    }

    private func retireOutgoing() {
        for old in outgoing {
            old.stop()
            old.view.removeFromSuperview()
        }
        outgoing.removeAll()
    }
}
