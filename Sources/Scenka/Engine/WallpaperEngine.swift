import AppKit
import ScenkaCore

/// Heart of the app: one `DisplayController` per display, scene selection,
/// and pausing according to `PowerMonitor` and the settings.
final class WallpaperEngine {
    let library: SceneLibrary
    let power = PowerMonitor()
    private(set) var config: AppConfig
    private var displays: [String: DisplayController] = [:]
    private var screenToken: NSObjectProtocol?
    private var aerialToken: NSObjectProtocol?
    private var recordToken: NSObjectProtocol?
    private var streamCacheToken: NSObjectProtocol?
    private var pendingRecording: DispatchWorkItem?

    /// Called whenever something the menu shows changes.
    var onStateChange: (() -> Void)?
    /// Posted on the main thread together with `onStateChange` (the library window listens).
    static let stateDidChange = Notification.Name("local.scenka.state-changed")

    private func changed() {
        onStateChange?()
        NotificationCenter.default.post(name: Self.stateDidChange, object: self)
    }

    init() {
        Paths.ensureDirectories()
        library = SceneLibrary(bundledRoot: Paths.bundledScenes, userRoot: Paths.userScenes)
        config = AppConfig.load()
    }

    func start() {
        library.reload()
        for problem in library.problems { Log.engine.error("Scena pominięta: \(problem, privacy: .public)") }
        library.onChange = { [weak self] in
            guard let self else { return }
            Log.engine.info("Biblioteka zmieniona: \(self.library.scenes.count, privacy: .public) scen")
            self.pruneStreamCache()
            self.applyAll(force: false)
            self.updateSystemWallpapers()
            self.changed()
        }
        library.startWatching()
        updateSystemWallpapers()
        aerialToken = NotificationCenter.default.addObserver(
            forName: AerialStore.didDownload, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateSystemWallpapers()
            self?.changed()
        }
        recordToken = NotificationCenter.default.addObserver(
            forName: SceneBaker.changed, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateSystemWallpapers()
            self?.changed()
        }
        scheduleRecording()
        // Copies of videos played from the network: a finished one goes to
        // System Settings and replaces the stream on the next loop.
        streamCacheToken = NotificationCenter.default.addObserver(
            forName: StreamCache.changed, object: nil, queue: .main
        ) { [weak self] note in
            // Progress only refreshes the menu and the library; a finished or
            // removed copy also changes the list in System Settings.
            let id = note.object as? String ?? ""
            let downloading = MainActor.assumeIsolated { () -> Bool in
                if case .downloading = StreamCache.shared.state(for: id) { return true }
                return false
            }
            if !downloading { self?.updateSystemWallpapers() }
            self?.changed()
        }
        MainActor.assumeIsolated { StreamCache.shared.limitBytes = Int64(config.streamCacheGB * 1_073_741_824) }
        let overlay = config.overlay
        MainActor.assumeIsolated { OverlayCenter.shared.apply(overlay) }
        CursorTracker.shared.enabled = config.cursorInteraction
        pruneStreamCache()

        power.onChange = { [weak self] in self?.updatePlayback() }
        power.start()

        screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // The system sends a few of these one after another; react after a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.rebuildDisplays() }
        }
        rebuildDisplays()
        updatePlayback()
    }

    func shutdown() {
        power.stop()
        for controller in displays.values { controller.close() }
        displays.removeAll()
        SystemWallpaper.publishDesktopWindows(false)
    }

    /// Video scenes for System Settings › Wallpaper (lock screen, screen saver).
    func updateSystemWallpapers() {
        SystemWallpaper.updateIndex(library: library, fitOverrides: config.fitOverrides, current: systemCurrent())
    }

    /// What "Jak na pulpicie" in System Settings plays: the desktop's scene as a
    /// video file (Metal scenes once recorded). Nil when there is none yet.
    private func systemCurrent() -> SystemWallpaper.Current? {
        let selection = config.defaultSelection
        guard let pkg = library.scene(id: selection.sceneID) else { return nil }
        let title = title(of: selection)
        let fit = fit(for: pkg.id)
        let fm = FileManager.default
        switch pkg.category {
        case .apple:
            guard let shot = aerialShot(of: selection), let file = AerialStore.shared.localFile(shot) else { return nil }
            let still = AerialStore.shared.poster(shot) ?? AerialStore.shared.thumbnail(shot)
            return SystemWallpaper.Current(title: title, video: file, still: still, fit: fit)
        case .animations:
            let job = SceneBaker.Job(sceneID: pkg.id, presetID: selection.presetID ?? pkg.defaultPresetID ?? "default")
            guard let loop = MainActor.assumeIsolated({ SceneBaker.shared.loop(job) }) else { return nil }
            return SystemWallpaper.Current(title: title, video: loop.video, still: loop.still, fit: SceneFit())
        default:
            guard !pkg.isBundled, let video = SystemWallpaper.videoFile(of: pkg) else { return nil }
            let still = pkg.manifest.thumbnail.map { pkg.url(for: $0) }.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            return SystemWallpaper.Current(title: title, video: video, still: still, fit: fit)
        }
    }

    /// Records the desktop's Metal scene for the lock screen, after it has
    /// stayed on for a moment (flicking through presets records nothing).
    private func scheduleRecording() {
        pendingRecording?.cancel()
        guard config.recordForLockScreen else { return }
        let selection = config.defaultSelection
        guard let pkg = library.scene(id: selection.sceneID), SceneBaker.canRecord(pkg) else { return }
        let job = SceneBaker.Job(sceneID: pkg.id, presetID: selection.presetID ?? pkg.defaultPresetID ?? "default")
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.config.defaultSelection.sceneID == job.sceneID else { return }
            MainActor.assumeIsolated { SceneBaker.shared.record(job) }
        }
        pendingRecording = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    /// Clock, date and weather over the wallpaper (menu › Nakładki).
    func setOverlay(_ change: (inout OverlaySettings) -> Void) {
        change(&config.overlay)
        config.save()
        let overlay = config.overlay
        MainActor.assumeIsolated { OverlayCenter.shared.apply(overlay) }
        changed()
    }

    /// Animations follow the cursor over the desktop (Ustawienia › Animacje).
    func setCursorInteraction(_ on: Bool) {
        config.cursorInteraction = on
        config.save()
        CursorTracker.shared.enabled = on
        changed()
    }

    /// Test aid: each display's Metal scene drawn off screen with the cursor at
    /// (x, y), 0..1 from the top left, as PNGs in Cache/Snapshots.
    func writePointerSnapshots(x: Float, y: Float) {
        for (index, controller) in displays.values.sorted(by: { $0.name < $1.name }).enumerated() {
            guard let renderer = controller.renderer as? MetalSceneRenderer else { continue }
            let screen = controller.screen
            let scale = screen.backingScaleFactor
            renderer.testPointer = SIMD3<Float>(x, y, 1)
            let image = renderer.renderImage(time: 30, width: Int(screen.frame.width * scale / 2),
                                             height: Int(screen.frame.height * scale / 2), pointHeight: screen.frame.height)
            renderer.testPointer = nil
            guard let image else { continue }
            let url = Paths.snapshots.appendingPathComponent("pointer-\(index).png")
            if PNGWriter.writePNG(image, to: url) {
                Log.engine.info("Migawka z kursorem: \(url.lastPathComponent, privacy: .public)")
            }
        }
    }

    /// Test aid: each display's scene with the overlay, as PNGs in Cache/Snapshots.
    func writeDesktopSnapshots() {
        for (index, controller) in displays.values.sorted(by: { $0.name < $1.name }).enumerated() {
            controller.desktopSnapshot { image in
                guard let image else { return }
                let url = Paths.snapshots.appendingPathComponent("desktop-\(index).png")
                if PNGWriter.writePNG(image, to: url) {
                    Log.engine.info("Migawka pulpitu: \(url.lastPathComponent, privacy: .public) \(image.width, privacy: .public)×\(image.height, privacy: .public)")
                }
            }
        }
    }

    /// Room for the copies of videos played from the network (Ustawienia › Filmy z sieci).
    func setStreamCacheGB(_ gb: Double) {
        config.streamCacheGB = min(500, max(1, gb))
        config.save()
        let bytes = Int64(config.streamCacheGB * 1_073_741_824)
        MainActor.assumeIsolated {
            StreamCache.shared.limitBytes = bytes
            StreamCache.shared.trim()
        }
        changed()
    }

    func setRecordForLockScreen(_ on: Bool) {
        config.recordForLockScreen = on
        config.save()
        scheduleRecording()
        changed()
    }

    // MARK: - Displays

    struct DisplayInfo {
        let uuid: String
        let name: String
        let selection: SceneSelection?
        let hasOwnScene: Bool
    }

    var displayList: [DisplayInfo] {
        NSScreen.screens.compactMap { screen in
            let uuid = screen.displayUUID
            return DisplayInfo(uuid: uuid, name: screen.localizedName,
                               selection: selection(for: uuid), hasOwnScene: config.perDisplay[uuid] != nil)
        }
    }

    private func rebuildDisplays() {
        let screens = NSScreen.screens
        let current = Set(screens.map(\.displayUUID))
        for (uuid, controller) in displays where !current.contains(uuid) {
            Log.engine.info("Odłączono monitor \(controller.name, privacy: .public)")
            controller.close()
            displays[uuid] = nil
        }
        for screen in screens {
            let uuid = screen.displayUUID
            if let controller = displays[uuid] {
                controller.update(screen: screen)
            } else {
                let controller = DisplayController(screen: screen)
                controller.onVisibilityChange = { [weak self] in self?.updatePlayback() }
                displays[uuid] = controller
                Log.engine.info("Monitor \(screen.localizedName, privacy: .public) \(Int(screen.frame.width), privacy: .public)×\(Int(screen.frame.height), privacy: .public) pt, skala \(screen.backingScaleFactor, privacy: .public)")
            }
        }
        applyAll(force: false)
        SystemWallpaper.publishDesktopWindows(!displays.isEmpty)
        changed()
    }

    // MARK: - Scenes

    func selection(for displayUUID: String) -> SceneSelection? {
        config.perDisplay[displayUUID] ?? config.defaultSelection
    }

    /// Shows a scene on every display (`displayUUID == nil`) or on one.
    /// `overrides` replace parameter values (e.g. any Apple film, not only the presets).
    func setScene(_ sceneID: String, preset: String?, overrides: [String: ParamValue]? = nil, displayUUID: String? = nil) {
        if library.scene(id: sceneID) == nil {
            // Just imported (e.g. `--import … --set`): the folder watcher may not have noticed it yet.
            library.reload()
        }
        guard library.scene(id: sceneID) != nil else {
            Log.engine.error("Brak sceny \(sceneID, privacy: .public)")
            return
        }
        let selection = SceneSelection(sceneID: sceneID, presetID: preset, overrides: overrides)
        if let displayUUID {
            config.perDisplay[displayUUID] = selection
        } else {
            config.defaultSelection = selection
            config.perDisplay.removeAll()
        }
        config.save()
        applyAll(force: false)
        updateSystemWallpapers()
        scheduleRecording()
        changed()
    }

    /// The display goes back to the shared scene.
    func clearDisplayScene(_ displayUUID: String) {
        config.perDisplay[displayUUID] = nil
        config.save()
        applyAll(force: false)
        changed()
    }

    /// Next scene from the library, on every display.
    func nextScene() {
        let scenes = library.scenes
        guard !scenes.isEmpty else { return }
        let currentID = config.defaultSelection.sceneID
        let index = scenes.firstIndex { $0.id == currentID } ?? -1
        let next = scenes[(index + 1) % scenes.count]
        setScene(next.id, preset: next.defaultPresetID)
    }

    /// Shows one of Apple's films from the catalog (a preset when there is one).
    func setAerial(_ shot: String, displayUUID: String? = nil) {
        guard AerialStore.isShotID(shot) else {
            Log.engine.error("Nieprawidłowy identyfikator filmu Apple")
            return
        }
        guard let pkg = library.scenes.first(where: { $0.category == .apple }) else { return }
        if let preset = pkg.presets.first(where: { $0.values?["asset"]?.queryString == shot }) {
            setScene(pkg.id, preset: preset.id, displayUUID: displayUUID)
            return
        }
        var overrides: [String: ParamValue] = ["asset": .string(shot)]
        if let url = AerialStore.shared.manifest[shot]?.url { overrides["url"] = .string(url.absoluteString) }
        setScene(pkg.id, preset: pkg.defaultPresetID, overrides: overrides, displayUUID: displayUUID)
    }

    /// The Apple film a selection plays, if it is the Apple scene.
    func aerialShot(of selection: SceneSelection?) -> String? {
        guard let selection, let pkg = library.scene(id: selection.sceneID), pkg.category == .apple else { return nil }
        let shot = pkg.resolvedValues(presetID: selection.presetID, overrides: selection.overrides)["asset"]?.queryString
        return shot?.isEmpty == false ? shot : nil
    }

    /// "Matrix (Metal) · Klasyczny", "Filmy Apple · Hongkong w nocy", "Mój film".
    func title(of selection: SceneSelection?) -> String {
        guard let selection, let pkg = library.scene(id: selection.sceneID) else { return "—" }
        if let shot = aerialShot(of: selection) {
            return "\(pkg.title) · \(AerialStore.shared.name(shot))"
        }
        if let preset = pkg.preset(selection.presetID ?? pkg.defaultPresetID), pkg.presets.count > 1 {
            return "\(pkg.title) · \(preset.title)"
        }
        return pkg.title
    }

    /// The picture fit of a video scene: the user's own choice, else the scene's.
    func fit(for sceneID: String) -> SceneFit {
        config.fitOverrides[sceneID] ?? library.scene(id: sceneID)?.manifest.fit ?? SceneFit()
    }

    func setFit(_ fit: SceneFit, for sceneID: String) {
        config.fitOverrides[sceneID] = fit
        config.save()
        applyAll(force: false)
        updateSystemWallpapers()
        changed()
    }

    /// Moves a user scene to the Trash.
    func deleteUserScene(_ sceneID: String) {
        guard let pkg = library.scene(id: sceneID), !pkg.isBundled else { return }
        NSWorkspace.shared.recycle([pkg.folder]) { [weak self] _, error in
            if let error {
                Log.engine.error("Usuwanie \(sceneID, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return
            }
            guard let self else { return }
            self.config.fitOverrides[sceneID] = nil
            if self.config.defaultSelection.sceneID == sceneID {
                self.config.defaultSelection = SceneSelection(sceneID: "matrix-metal", presetID: "classic")
            }
            self.config.perDisplay = self.config.perDisplay.filter { $0.value.sceneID != sceneID }
            self.config.save()
            self.reloadLibrary()
        }
    }

    /// Copies whose scene was deleted go too.
    private func pruneStreamCache() {
        let ids = Set(library.scenes.map(\.id))
        MainActor.assumeIsolated { StreamCache.shared.prune(keeping: ids) }
    }

    func reloadLibrary() {
        library.reload()
        pruneStreamCache()
        applyAll(force: true)
        updateSystemWallpapers()
        changed()
    }

    private func applyAll(force: Bool) {
        for controller in displays.values { apply(controller, force: force) }
    }

    private func apply(_ controller: DisplayController, force: Bool) {
        var selection = selection(for: controller.displayUUID)
        var pkg = selection.flatMap { library.scene(id: $0.sceneID) }
        if pkg == nil, let first = library.scenes.first {
            pkg = first
            selection = SceneSelection(sceneID: first.id, presetID: first.defaultPresetID)
        }
        guard var pkg, var selection else { return }
        if selection.presetID == nil { selection.presetID = pkg.defaultPresetID }
        if let fit = config.fitOverrides[pkg.id] {
            var manifest = pkg.manifest
            manifest.fit = fit
            pkg = ScenePackage(manifest: manifest, folder: pkg.folder, isBundled: pkg.isBundled)
        }
        controller.show(pkg, selection: selection, effects: effects(for: effectsKey(selection)),
                        paused: shouldPause(controller), fps: effectiveFPS, force: force)
    }

    // MARK: - Effects

    /// What the effects belong to: one card of the library. An Apple film, a preset
    /// of an animation, or a whole scene when it has only one look (videos).
    func effectsKey(_ selection: SceneSelection) -> String {
        guard let pkg = library.scene(id: selection.sceneID) else { return selection.sceneID }
        if let shot = aerialShot(of: selection) { return "\(pkg.id)/\(shot)" }
        if pkg.presets.count > 1 { return "\(pkg.id)/\(selection.presetID ?? pkg.defaultPresetID ?? "")" }
        return pkg.id
    }

    /// "Matrix (Metal) · Klasyczny" for a key of `effectsKey`.
    func effectsTitle(_ key: String) -> String {
        let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
        guard let pkg = library.scene(id: parts[0]) else { return key }
        guard parts.count > 1 else { return pkg.title }
        if pkg.category == .apple { return "\(pkg.title) · \(AerialStore.shared.name(parts[1]))" }
        return pkg.preset(parts[1]).map { "\(pkg.title) · \($0.title)" } ?? pkg.title
    }

    func effects(for key: String) -> SceneEffects {
        config.effects[key] ?? SceneEffects()
    }

    /// The scenes on screen now, once each (two displays with the same scene: one entry).
    var effectTargets: [(key: String, title: String)] {
        var seen = Set<String>()
        var result: [(key: String, title: String)] = []
        for controller in displays.values.sorted(by: { $0.name < $1.name }) {
            guard let selection = controller.selection else { continue }
            let key = effectsKey(selection)
            if seen.insert(key).inserted { result.append((key, title(of: selection))) }
        }
        return result
    }

    /// Dimming and blur of one scene; the displays showing it change at once.
    /// `save: false` while a slider is being dragged (saved when it is let go).
    func setEffects(_ key: String, save: Bool = true, _ change: (inout SceneEffects) -> Void) {
        var effects = effects(for: key)
        change(&effects)
        effects = effects.clamped
        config.effects[key] = effects.isNone ? nil : effects
        for controller in displays.values {
            if let selection = controller.selection, effectsKey(selection) == key { controller.applyEffects(effects) }
        }
        if save {
            config.save()
            changed()
        }
    }

    // MARK: - Pausing and energy

    var effectiveFPS: Int {
        if power.onBattery && config.energy.reduceFPSOnBattery { return 30 }
        return config.smoothFPS
    }

    /// Developer flag: no automatic pausing (lock, occlusion, energy).
    /// `defaults write local.scenka.app debugAlwaysPlay -bool true`
    private var alwaysPlay: Bool { UserDefaults.standard.bool(forKey: "debugAlwaysPlay") }

    /// Why the wallpaper is paused (shown in the menu), or `nil`.
    var pauseReason: String? {
        if config.userPaused { return "wstrzymane ręcznie" }
        if alwaysPlay { return nil }
        return power.pauseReason(config.energy)
    }

    private func shouldPause(_ controller: DisplayController) -> Bool {
        if pauseReason != nil { return true }
        if alwaysPlay { return false }
        // Behind a locked screen (e.g. the remote-session curtain) the window counts as
        // occluded; with "play when locked" occlusion is ignored then.
        if config.energy.playWhenLocked && power.screenLocked { return false }
        if config.energy.pauseWhenHidden && !controller.isVisible { return true }
        return false
    }

    private var lastLoggedState = ""

    func updatePlayback() {
        let fps = effectiveFPS
        var states: [String] = []
        for controller in displays.values.sorted(by: { $0.name < $1.name }) {
            let paused = shouldPause(controller)
            controller.setFPS(fps)
            controller.setPaused(paused)
            states.append("\(controller.name)=\(paused ? "pauza" : "gra")")
        }
        let state = "\(states.joined(separator: ", ")) · \(fps) kl./s · \(pauseReason ?? "bez przeszkód")"
        if state != lastLoggedState {
            lastLoggedState = state
            Log.engine.info("Odtwarzanie: \(state, privacy: .public)")
        }
        changed()
    }

    func setUserPaused(_ paused: Bool) {
        config.userPaused = paused
        config.save()
        updatePlayback()
    }

    func togglePause() { setUserPaused(!config.userPaused) }

    func updateEnergy(_ change: (inout EnergySettings) -> Void) {
        change(&config.energy)
        config.save()
        updatePlayback()
    }

    func setSmoothFPS(_ fps: Int) {
        config.smoothFPS = fps
        config.save()
        updatePlayback()
    }

    // MARK: - Diagnostics

    /// Saves a picture of every display to `Cache/Snapshots` (for tests and thumbnails).
    func writeSnapshots(_ done: (([URL]) -> Void)? = nil) {
        let group = DispatchGroup()
        var written: [URL] = []
        for (index, controller) in displays.values.sorted(by: { $0.name < $1.name }).enumerated() {
            group.enter()
            let sceneID = controller.selection?.sceneID ?? "brak"
            let preset = controller.selection?.presetID ?? "-"
            controller.snapshot { image in
                if let image {
                    let url = Paths.snapshots.appendingPathComponent("\(sceneID)-\(preset)-\(index).png")
                    if PNGWriter.writePNG(image, to: url) { written.append(url) }
                    Log.engine.info("Migawka: \(url.lastPathComponent, privacy: .public) \(image.width, privacy: .public)×\(image.height, privacy: .public)")
                } else {
                    Log.engine.error("Migawka nieudana: \(sceneID, privacy: .public)")
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { done?(written) }
    }
}
