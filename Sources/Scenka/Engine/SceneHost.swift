import AppKit
import CoreImage
import ScenkaCore

/// Holds one scene's view on the desktop and puts the scene's effects on it:
/// black over it for dimming, a Core Image blur (drawn by the window server,
/// so it works the same for Metal, video and web scenes).
///
/// With blur on, the scene view reaches past the screen edges by about two
/// radii: a blur fades out at the edges of what it blurs, and that fade then
/// falls outside the screen instead of darkening its borders.
final class SceneHost: NSView {
    let sceneView: NSView
    private weak var renderer: SceneRenderer?
    private let dimView = NSView()
    private(set) var effects = SceneEffects()
    private var margin: CGFloat = 0

    init(frame: NSRect, renderer: SceneRenderer) {
        self.sceneView = renderer.view
        self.renderer = renderer
        super.init(frame: frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        layer?.masksToBounds = false
        autoresizingMask = [.width, .height]

        sceneView.autoresizingMask = []
        sceneView.frame = bounds
        addSubview(sceneView)

        dimView.wantsLayer = true
        dimView.layer?.backgroundColor = NSColor.black.cgColor
        dimView.alphaValue = 0
        dimView.isHidden = true
        dimView.frame = bounds
        addSubview(dimView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The desktop window takes no clicks; nothing here should either.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        apply(effects)   // the blur radius follows the screen height
    }

    /// The dimming reaches past the edges too, or the blur would soften its border.
    private func placeSceneView() {
        let frame = bounds.insetBy(dx: -margin, dy: -margin)
        sceneView.frame = frame
        dimView.frame = frame
    }

    /// Blur radius in points for a strength of 1: 2.5% of the screen height
    /// (about 40 pt on a 1620 pt high screen).
    static func maxRadius(forHeight height: CGFloat) -> CGFloat {
        max(12, height * 0.025)
    }

    func apply(_ effects: SceneEffects) {
        let effects = effects.clamped
        self.effects = effects

        dimView.isHidden = effects.dim < 0.005
        dimView.alphaValue = CGFloat(effects.dim)

        let radius = effects.blur < 0.005 ? 0 : CGFloat(effects.blur) * Self.maxRadius(forHeight: bounds.height)
        // Video scenes blur their own player layers; the rest is blurred here.
        let selfBlurred = renderer?.setBlur(radius) ?? false
        contentFilters = selfBlurred ? [] : (blurFilters(radius) ?? [])
        margin = radius > 0 ? (radius * 2).rounded(.up) : 0
        placeSceneView()
    }
}
