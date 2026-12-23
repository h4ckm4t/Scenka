import AppKit
import ScenkaCore

/// `scenka://` links: control from Terminal, Shortcuts, scripts and the browser.
///
///     open -g "scenka://set?id=matrix-webgl&preset=3d"          # every display
///     open -g "scenka://set?id=matrix-metal&display=<UUID>"     # one display
///     open -g "scenka://pause"   ·  "scenka://resume"  ·  "scenka://toggle"
///     open -g "scenka://next"    ·  "scenka://reload"  ·  "scenka://snapshot"
///     open -g "scenka://fps?value=30"                          # 30 or 60 fps for scenes drawn in code
///     open -g "scenka://set?shot=HK_B005_C011"                  # any film from Apple's catalog
///     open "scenka://library?section=apple"                     # the library window (apple, youtube, live…)
///     open "scenka://settings"                                  # the settings window
///     open "scenka://shadertoy?url=https://www.shadertoy.com/view/…"  # the shader window, prefilled
///     open "scenka://sites?url=https://motionbgs.com/…"         # wallpaper sites, at that page
///     open "scenka://pixabay"                                   # Pixabay's free videos
///     open -g "scenka://effects?dim=0.4&blur=0.5"               # dimming and blur of the scene on screen (0…1)
///
/// Any web page can open such a link too, so it only does harmless things:
/// switching to a scene already in the library, its dimming and blur, pausing,
/// a snapshot to the cache.
/// `scenka://import?url=…&t=…` (browser bookmarklet) only opens the import
/// window, prefilled; the import itself has to be confirmed there.
enum URLCommands {
    static func handle(_ url: URL, engine: WallpaperEngine) {
        guard url.scheme?.lowercased() == "scenka" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var query: [String: String] = [:]
        for item in items { if let value = item.value { query[item.name] = value } }

        let command = (url.host ?? "").lowercased()
        Log.app.info("Link: \(command, privacy: .public)")
        switch command {
        case "set":
            if let shot = query["shot"] {
                engine.setAerial(shot, displayUUID: query["display"])
                return
            }
            guard let id = query["id"] else { return }
            engine.setScene(id, preset: query["preset"], displayUUID: query["display"])
        case "pause":
            engine.setUserPaused(true)
        case "resume":
            engine.setUserPaused(false)
        case "toggle":
            engine.togglePause()
        case "next":
            engine.nextScene()
        case "reload":
            engine.reloadLibrary()
        case "snapshot":
            engine.writeSnapshots()
        case "snapshot-import":   // test aids below: only with the debug switch on
            MainActor.assumeIsolated { if DebugCommands.enabled { ImportWindowController.shared.writeSnapshot() } }
        case "library":
            let section = query["section"].flatMap(SceneCategory.init(rawValue:)).map { LibraryModel.Section.category($0) }
            MainActor.assumeIsolated { LibraryWindowController.shared.show(section: section) }
        case "dump-menu":   // the menu as text in Cache/Snapshots/menu.txt
            MainActor.assumeIsolated { if DebugCommands.enabled { StatusMenuController.current?.dumpToLog() } }
        case "shadertoy":   // only opens the window; adding needs a click
            let link = query["url"].flatMap { Shadertoy.shaderID(from: $0) != nil ? $0 : nil }
            MainActor.assumeIsolated { ShadertoyWindowController.shared.show(link: link, fetch: false) }
        case "shadertoy-test":   // test aid: preview code from a file, state to the log
            MainActor.assumeIsolated {
                guard DebugCommands.enabled else { return }
                if let path = query["api"], let data = FileManager.default.contents(atPath: path) {
                    ShadertoyWindowController.shared.testAPI(data)
                } else if let add = query["add"] {
                    ShadertoyWindowController.shared.testAdd(setAsWallpaper: add == "set")
                } else if let path = query["path"], let code = try? String(contentsOfFile: path, encoding: .utf8) {
                    ShadertoyWindowController.shared.testCode(code, name: query["name"] ?? "Test")
                } else {
                    ShadertoyWindowController.shared.logState()
                    ShadertoyWindowController.shared.writeSnapshot()
                }
            }
        case "sites":   // only opens the window (MoeWalls or MotionBGs pages); downloading needs a click
            let page = query["url"].flatMap(WallpaperSite.link)
            MainActor.assumeIsolated { WallpaperSitesWindowController.shared.show(url: page) }
        case "sites-test":   // test aid: state to the log and snapshots, or a click on the page
            MainActor.assumeIsolated {
                guard DebugCommands.enabled else { return }
                if let selector = query["click"] {
                    WallpaperSitesWindowController.shared.testClick(selector)
                } else {
                    WallpaperSitesWindowController.shared.logState()
                    WallpaperSitesWindowController.shared.writeSnapshot()
                }
            }
        case "pixabay":   // only opens the window; downloading needs a click
            MainActor.assumeIsolated { PixabayWindowController.shared.show() }
        case "pixabay-test":   // test aid: a search, a pick, or state to the log and a snapshot
            MainActor.assumeIsolated {
                guard DebugCommands.enabled else { return }
                if let text = query["q"] {
                    PixabayWindowController.shared.testSearch(text)
                } else if let index = query["pick"].flatMap(Int.init) {
                    PixabayWindowController.shared.testPick(index)
                } else {
                    PixabayWindowController.shared.logState()
                    PixabayWindowController.shared.writeSnapshot()
                }
            }
        case "settings":   // the settings window
            MainActor.assumeIsolated { SettingsWindowController.shared.show() }
        case "snapshot-settings":
            MainActor.assumeIsolated { if DebugCommands.enabled { SettingsWindowController.shared.writeSnapshot() } }
        case "pointer-shot":   // the Metal scene with a cursor at x, y (0..1), Cache/Snapshots/pointer-N.png
            if MainActor.assumeIsolated({ DebugCommands.enabled }) {
                engine.writePointerSnapshots(x: query["x"].flatMap(Float.init) ?? 0.5, y: query["y"].flatMap(Float.init) ?? 0.5)
            }
        case "desktop-shot":   // the scene with the overlay, Cache/Snapshots/desktop-N.png
            if MainActor.assumeIsolated({ DebugCommands.enabled }) { engine.writeDesktopSnapshots() }
        case "snapshot-library":
            MainActor.assumeIsolated { if DebugCommands.enabled { LibraryWindowController.shared.writeSnapshot() } }
        case "debug":   // test aids, off unless `defaults write local.scenka.app debugCommands -bool true`
            MainActor.assumeIsolated { DebugCommands.handle(query) }
        case "effects":
            let dim = query["dim"].flatMap(Double.init)
            let blur = query["blur"].flatMap(Double.init)
            for target in engine.effectTargets {
                engine.setEffects(target.key) { effects in
                    if let dim { effects.dim = dim }
                    if let blur { effects.blur = blur }
                }
            }
        case "fps":
            if let value = query["value"].flatMap(Int.init), [30, 60].contains(value) { engine.setSmoothFPS(value) }
        case "import":
            // Only opens the window, prefilled; importing needs a click.
            let link = query["url"].flatMap { ImportModel.looksLikeLink($0) ? $0 : nil }
            let start = query["t"].flatMap(Double.init).map { max(0, $0) }
            MainActor.assumeIsolated {
                ImportWindowController.shared.show(link: link, start: start)
            }
        default:
            Log.app.error("Nieznane polecenie: \(command, privacy: .public)")
        }
    }
}
