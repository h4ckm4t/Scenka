import AppKit
import ServiceManagement
import ScenkaCore

/// Menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", checked: Bool = false, enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
        isEnabled = enabled
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

/// Icon in the menu bar: scene and preset choice (all displays or one),
/// pause, energy settings.
final class StatusMenuController: NSObject, NSMenuDelegate {
    /// The app's one menu (for the `scenka://dump-menu` test aid).
    static weak var current: StatusMenuController?

    private let engine: WallpaperEngine
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var menuIsOpen = false

    init(engine: WallpaperEngine) {
        self.engine = engine
        super.init()
        let image = NSImage(systemSymbolName: "sparkles.tv", accessibilityDescription: "Scenka")
            ?? NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: "Scenka")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "Scenka – animowane tapety"
        menu.delegate = self
        menu.autoenablesItems = false
        StatusMenuController.current = self
        statusItem.menu = menu
        engine.onStateChange = { [weak self] in self?.updateIcon() }
        AerialStore.shared.onChange = { [weak self] in
            guard let self else { return }
            self.updateIcon()
            if self.menuIsOpen { self.rebuild() }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }

    func menuWillOpen(_ menu: NSMenu) { menuIsOpen = true }

    /// Test aid (`scenka://debug?do=menu`): opens the menu as a click would,
    /// runs `action` while it is open, then closes it.
    func openForTest(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        nonisolated(unsafe) let menu = self.menu
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated {
                action()
                menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        statusItem.button?.performClick(nil)
    }
    func menuDidClose(_ menu: NSMenu) { menuIsOpen = false }

    /// Test aid: the menu as an indented list in the log, as it would open now.
    func dumpToLog() {
        rebuild()
        var lines: [String] = []
        func walk(_ menu: NSMenu, _ depth: Int) {
            for item in menu.items {
                if item.isSeparatorItem { lines.append(String(repeating: "  ", count: depth) + "—"); continue }
                let mark = item.state == .on ? "✓ " : ""
                let picture = item.image != nil ? " [obraz]" : ""
                let key = item.keyEquivalent.isEmpty ? "" : " ⌘" + item.keyEquivalent.uppercased()
                lines.append(String(repeating: "  ", count: depth) + mark + item.title + key + picture + (item.isEnabled ? "" : " (nieaktywne)"))
                if let submenu = item.submenu { walk(submenu, depth + 1) }
            }
        }
        walk(menu, 0)
        let text = lines.joined(separator: "\n")
        try? text.write(to: Paths.snapshots.appendingPathComponent("menu.txt"), atomically: true, encoding: .utf8)
        Log.app.info("Menu (\(lines.count, privacy: .public) pozycji): Cache/Snapshots/menu.txt")
    }

    private func updateIcon() {
        statusItem.button?.appearsDisabled = engine.pauseReason != nil
        let downloads = AerialStore.shared.downloads
        statusItem.button?.toolTip = downloads.isEmpty
            ? "Scenka – animowane tapety"
            : "Scenka – pobieram: " + downloads.keys.map { AerialStore.shared.name($0) }.joined(separator: ", ")
    }

    private func rebuild() {
        menu.removeAllItems()

        let shared = engine.config.defaultSelection
        let sharedTitle = engine.title(of: shared)
        let header = NSMenuItem(title: "Scenka: \(sharedTitle)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if let reason = engine.pauseReason {
            let paused = NSMenuItem(title: "⏸ Wstrzymane: \(reason)", action: nil, keyEquivalent: "")
            paused.isEnabled = false
            menu.addItem(paused)
        }
        let store = AerialStore.shared
        for (shot, fraction) in store.downloads.sorted(by: { $0.key < $1.key }) {
            let item = NSMenuItem(title: "⬇︎ Pobieram: \(store.name(shot)) \(Int(fraction * 100))%", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())

        // Scenes on every display.
        let displays = engine.displayList
        let allTitle = displays.count > 1 ? "Wszystkie monitory" : "Sceny"
        let allHeader = NSMenuItem(title: allTitle, action: nil, keyEquivalent: "")
        allHeader.isEnabled = false
        menu.addItem(allHeader)
        let anyOwn = displays.contains { $0.hasOwnScene }
        addSceneItems(to: menu, current: anyOwn ? nil : shared, displayUUID: nil)
        if !anyOwn { addCurrentSceneItems(to: menu, sceneID: shared.sceneID) }

        // A separate scene per display.
        if displays.count > 1 {
            menu.addItem(.separator())
            for display in displays {
                let item = NSMenuItem(title: "\(display.name): \(engine.title(of: display.selection))", action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                if display.hasOwnScene {
                    submenu.addItem(ActionItem("Jak pozostałe monitory") { [weak self] in
                        self?.engine.clearDisplayScene(display.uuid)
                    })
                    submenu.addItem(.separator())
                }
                addSceneItems(to: submenu, current: display.hasOwnScene ? display.selection : nil, displayUUID: display.uuid)
                if display.hasOwnScene, let id = display.selection?.sceneID {
                    addCurrentSceneItems(to: submenu, sceneID: id)
                }
                item.submenu = submenu
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let pausedByUser = engine.config.userPaused
        menu.addItem(ActionItem(pausedByUser ? "Wznów" : "Wstrzymaj", key: "p") { [weak self] in
            self?.engine.togglePause()
        })
        menu.addItem(ActionItem("Następna scena", key: "n") { [weak self] in
            self?.engine.nextScene()
        })

        menu.addItem(.separator())
        menu.addItem(overlayItem())
        menu.addItem(effectsItem())
        menu.addItem(energyItem())
        menu.addItem(lockScreenItem())
        menu.addItem(ActionItem("Ustawienia…", key: ",") {
            MainActor.assumeIsolated { SettingsWindowController.shared.show() }
        })

        menu.addItem(.separator())
        menu.addItem(ActionItem("Biblioteka…", key: "l") {
            MainActor.assumeIsolated { LibraryWindowController.shared.show() }
        })
        menu.addItem(ActionItem("Dodaj z YouTube…", key: "i") {
            MainActor.assumeIsolated { ImportWindowController.shared.show() }
        })
        menu.addItem(ActionItem("Dodaj shader ze Shadertoy…") {
            MainActor.assumeIsolated { ShadertoyWindowController.shared.show() }
        })
        menu.addItem(ActionItem("Tapety ze stron (MoeWalls, MotionBGs)…") {
            MainActor.assumeIsolated { WallpaperSitesWindowController.shared.show() }
        })
        menu.addItem(ActionItem("Filmy z Pixabay…") {
            MainActor.assumeIsolated { PixabayWindowController.shared.show() }
        })
        menu.addItem(ActionItem("Otwórz folder scen…") {
            NSWorkspace.shared.open(Paths.userScenes)
        })
        menu.addItem(ActionItem("Odśwież bibliotekę", key: "r") { [weak self] in
            self?.engine.reloadLibrary()
        })
        menu.addItem(ActionItem("Uruchamiaj przy logowaniu", checked: SMAppService.mainApp.status == .enabled) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch {
                Log.app.error("Logowanie: \(String(describing: error), privacy: .public)")
            }
        })
        if !engine.library.problems.isEmpty {
            let problems = NSMenuItem(title: "⚠︎ Pominięte sceny: \(engine.library.problems.count)", action: nil, keyEquivalent: "")
            problems.toolTip = engine.library.problems.joined(separator: "\n")
            problems.isEnabled = false
            menu.addItem(problems)
        }

        menu.addItem(.separator())
        menu.addItem(ActionItem("O Scence…") {
            AboutPanel.show()
        })
        menu.addItem(ActionItem("Zakończ Scenkę", key: "q") {
            NSApp.terminate(nil)
        })
    }

    /// The scene list. Scenes drawn in code and Apple's films stay at the top
    /// level; the user's own videos go into one submenu per source (YouTube,
    /// live streams, files…), so a dozen imports do not stretch the main menu.
    private func addSceneItems(to menu: NSMenu, current: SceneSelection?, displayUUID: String?) {
        let scenes = engine.library.scenes
        for pkg in scenes where pkg.category == .animations {
            addCodeScene(pkg, to: menu, current: current, displayUUID: displayUUID)
        }
        if let apple = scenes.first(where: { $0.category == .apple }) {
            menu.addItem(appleItem(apple, current: current, displayUUID: displayUUID))
        }
        for category in SceneCategory.allCases where category.isUserContent {
            let members = scenes.filter { $0.category == category }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            guard !members.isEmpty else { continue }
            let item = NSMenuItem(title: "\(category.title) (\(members.count))", action: nil, keyEquivalent: "")
            item.image = symbol(category.symbol)
            item.state = members.contains { $0.id == current?.sceneID } ? .on : .off
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for pkg in members {
                let entry = ActionItem(pkg.title, checked: current?.sceneID == pkg.id) { [weak self] in
                    self?.engine.setScene(pkg.id, preset: pkg.defaultPresetID, displayUUID: displayUUID)
                }
                entry.image = thumbnail(of: pkg)
                submenu.addItem(entry)
            }
            submenu.addItem(.separator())
            submenu.addItem(ActionItem("Pokaż w bibliotece…") {
                MainActor.assumeIsolated { LibraryWindowController.shared.show(section: .category(category)) }
            })
            item.submenu = submenu
            menu.addItem(item)
        }
    }

    /// A Metal or web scene: its presets in a submenu.
    private func addCodeScene(_ pkg: ScenePackage, to menu: NSMenu, current: SceneSelection?, displayUUID: String?) {
        let isCurrent = current?.sceneID == pkg.id
        guard pkg.presets.count > 1 else {
            menu.addItem(ActionItem(pkg.title, checked: isCurrent) { [weak self] in
                self?.engine.setScene(pkg.id, preset: pkg.defaultPresetID, displayUUID: displayUUID)
            })
            return
        }
        let item = NSMenuItem(title: pkg.title, action: nil, keyEquivalent: "")
        item.state = isCurrent ? .on : .off
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let currentPreset = current?.presetID ?? pkg.defaultPresetID
        for preset in pkg.presets {
            let entry = ActionItem(preset.title, checked: isCurrent && currentPreset == preset.id) { [weak self] in
                self?.engine.setScene(pkg.id, preset: preset.id, displayUUID: displayUUID)
            }
            entry.image = MainActor.assumeIsolated {
                SceneThumbnails.shared.menuImage(SceneThumbnails.shared.renderedFileIfReady(sceneID: pkg.id, presetID: preset.id))
            }
            submenu.addItem(entry)
        }
        item.submenu = submenu
        menu.addItem(item)
    }

    /// Apple's films: the five presets, the other films already on disk, and the
    /// whole catalog in the library.
    private func appleItem(_ pkg: ScenePackage, current: SceneSelection?, displayUUID: String?) -> NSMenuItem {
        let store = AerialStore.shared
        let currentShot = current?.sceneID == pkg.id ? engine.aerialShot(of: current) : nil
        let item = NSMenuItem(title: pkg.title, action: nil, keyEquivalent: "")
        item.state = currentShot != nil ? .on : .off
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        var shots = pkg.presets.compactMap { $0.values?["asset"]?.queryString }
        for entry in store.catalog where !shots.contains(entry.shotID) && store.localFile(entry.shotID) != nil {
            shots.append(entry.shotID)
        }
        if let currentShot, !shots.contains(currentShot) { shots.append(currentShot) }
        for shot in shots {
            var title = store.name(shot)
            if let fraction = store.downloads[shot] {
                title += " (pobieram \(Int(fraction * 100))%)"
            } else if store.localFile(shot) == nil {
                title += " ⬇︎"
            }
            let entry = ActionItem(title, checked: shot == currentShot) { [weak self] in
                self?.engine.setAerial(shot, displayUUID: displayUUID)
            }
            entry.image = MainActor.assumeIsolated { SceneThumbnails.shared.menuImage(store.thumbnail(shot)) }
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        submenu.addItem(ActionItem("Wszystkie filmy Apple (\(store.catalog.count))…") {
            MainActor.assumeIsolated { LibraryWindowController.shared.show(section: .category(.apple)) }
        })
        item.submenu = submenu
        return item
    }

    private func thumbnail(of pkg: ScenePackage) -> NSImage? {
        let file = pkg.manifest.thumbnail.map { pkg.url(for: $0) }
        return MainActor.assumeIsolated { SceneThumbnails.shared.menuImage(file) }
    }

    private func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    /// Picture fit for a video scene and deleting the user's own scene.
    private func addCurrentSceneItems(to menu: NSMenu, sceneID: String) {
        guard let pkg = engine.library.scene(id: sceneID) else { return }
        let isVideo = pkg.manifest.kind == .video || pkg.manifest.kind == .stream
        guard isVideo || !pkg.isBundled else { return }
        menu.addItem(.separator())
        if isVideo {
            let fit = engine.fit(for: sceneID)
            let item = NSMenuItem(title: "Dopasowanie obrazu", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            submenu.addItem(ActionItem("Wypełnij ekran (przytnij brzegi)", checked: fit.mode == .fill) { [weak self] in
                self?.engine.setFit(SceneFit(mode: .fill, anchorX: fit.anchorX, anchorY: fit.anchorY), for: sceneID)
            })
            submenu.addItem(ActionItem("Cały kadr na rozmytym tle", checked: fit.mode == .fitBlur) { [weak self] in
                self?.engine.setFit(SceneFit(mode: .fitBlur, anchorX: fit.anchorX, anchorY: fit.anchorY), for: sceneID)
            })
            submenu.addItem(.separator())
            for (title, y) in [("Kadr: góra", 0.0), ("Kadr: środek", 0.5), ("Kadr: dół", 1.0)] {
                let checked = fit.mode == .fill && abs(fit.anchorY - y) < 0.01
                submenu.addItem(ActionItem(title, checked: checked, enabled: fit.mode == .fill) { [weak self] in
                    self?.engine.setFit(SceneFit(mode: .fill, anchorX: fit.anchorX, anchorY: y), for: sceneID)
                })
            }
            item.submenu = submenu
            menu.addItem(item)
        }
        if !pkg.isBundled {
            menu.addItem(ActionItem("Usuń scenę „\(pkg.title)”…") { [weak self] in
                self?.confirmDelete(pkg)
            })
        }
    }

    private func confirmDelete(_ pkg: ScenePackage) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Usunąć scenę „\(pkg.title)”?"
        alert.informativeText = "Folder sceny trafi do Kosza, więc można go jeszcze przywrócić."
        alert.addButton(withTitle: "Przenieś do Kosza")
        alert.addButton(withTitle: "Anuluj")
        if alert.runModal() == .alertFirstButtonReturn {
            engine.deleteUserScene(pkg.id)
        }
    }

    /// The lock screen and the screen saver: the wallpaper extension plays video
    /// files, so an animation is recorded into a loop first.
    private func lockScreenItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Ekran blokady i wygaszacz", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let selection = engine.config.defaultSelection
        var status = ""
        if let pkg = engine.library.scene(id: selection.sceneID) {
            let title = engine.title(of: selection)
            if SceneBaker.canRecord(pkg) {
                let job = SceneBaker.Job(sceneID: pkg.id, presetID: selection.presetID ?? pkg.defaultPresetID ?? "default")
                switch MainActor.assumeIsolated({ SceneBaker.shared.state(job) }) {
                case .ready: status = "✓ \(title): gotowe"
                case .recording(let f): status = "\(title): nagrywam \(Int(f * 100))%"
                case .queued: status = "\(title): czeka na nagranie"
                case .none: status = engine.config.recordForLockScreen ? "\(title): nagra się za chwilę" : "\(title): nienagrana"
                }
            } else if pkg.manifest.kind == .web {
                status = "\(title): strona WebGL, zostaje poprzednia scena"
            } else if pkg.manifest.kind == .stream {
                status = "\(title): transmisja, zostaje poprzednia scena"
            } else {
                status = "✓ \(title)"
            }
        }
        let header = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        header.isEnabled = false
        submenu.addItem(header)
        let hint = NSMenuItem(title: "W Ustawieniach wybierz „Jak na pulpicie” (sekcja Scenka)", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        submenu.addItem(hint)
        submenu.addItem(.separator())
        submenu.addItem(ActionItem("Nagrywaj animację z pulpitu (ok. 50 MB na preset)", checked: engine.config.recordForLockScreen) { [weak self] in
            guard let self else { return }
            self.engine.setRecordForLockScreen(!self.engine.config.recordForLockScreen)
        })
        // Every Matrix and Soft Motion preset in the screen saver list, not only the one on the desktop.
        let (jobs, states) = MainActor.assumeIsolated { () -> ([SceneBaker.Job], [SceneBaker.State]) in
            let jobs = SceneBaker.shared.allJobs()
            return (jobs, jobs.map { SceneBaker.shared.state($0) })
        }
        let ready = states.filter { $0 == .ready }.count
        let busy = states.contains { state in
            if case .recording = state { return true }
            return state == .queued
        }
        if !jobs.isEmpty {
            if ready == jobs.count {
                let done = NSMenuItem(title: "✓ Wszystkie animacje nagrane (\(ready))", action: nil, keyEquivalent: "")
                done.isEnabled = false
                submenu.addItem(done)
            } else if busy {
                let working = NSMenuItem(title: "Nagrywam animacje: \(ready) z \(jobs.count)", action: nil, keyEquivalent: "")
                working.isEnabled = false
                submenu.addItem(working)
            } else {
                let missing = jobs.count - ready
                submenu.addItem(ActionItem("Nagraj wszystkie animacje (\(missing), ok. \(missing * 50) MB)") {
                    MainActor.assumeIsolated { SceneBaker.shared.recordAll() }
                })
            }
        }
        submenu.addItem(ActionItem("Otwórz Ustawienia › Tapeta…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        })
        item.submenu = submenu
        return item
    }

    /// Clock, date and weather over the wallpaper.
    /// Dimming and blur of the scene on screen (each scene keeps its own).
    private func effectsItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Efekty obrazu", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let targets = engine.effectTargets
        for (index, target) in targets.enumerated() {
            if index > 0 { submenu.addItem(.separator()) }
            let header = NSMenuItem(title: target.title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            submenu.addItem(header)
            let effects = engine.effects(for: target.key)

            let dimItem = NSMenuItem(title: effects.dim < 0.005 ? "Przyciemnienie" : "Przyciemnienie: \(Int((effects.dim * 100).rounded()))%",
                                     action: nil, keyEquivalent: "")
            let dimMenu = NSMenu()
            for (value, title) in [(0.0, "Bez przyciemnienia"), (0.2, "20%"), (0.4, "40%"), (0.6, "60%"), (0.8, "80%")] {
                dimMenu.addItem(ActionItem(title, checked: abs(effects.dim - value) < 0.05) { [weak self] in
                    self?.engine.setEffects(target.key) { $0.dim = value }
                })
            }
            dimItem.submenu = dimMenu
            submenu.addItem(dimItem)

            let blurLevels = [(0.0, "Bez rozmycia"), (0.25, "Lekkie"), (0.5, "Średnie"), (1.0, "Mocne")]
            let blurName = blurLevels.first { abs(effects.blur - $0.0) < 0.05 }?.1.lowercased() ?? "\(Int((effects.blur * 100).rounded()))%"
            let blurItem = NSMenuItem(title: effects.blur < 0.005 ? "Rozmycie" : "Rozmycie: \(blurName)", action: nil, keyEquivalent: "")
            let blurMenu = NSMenu()
            for (value, title) in blurLevels {
                blurMenu.addItem(ActionItem(title, checked: abs(effects.blur - value) < 0.05) { [weak self] in
                    self?.engine.setEffects(target.key) { $0.blur = value }
                })
            }
            blurItem.submenu = blurMenu
            submenu.addItem(blurItem)

            if !effects.isNone {
                submenu.addItem(ActionItem("Bez efektów") { [weak self] in
                    self?.engine.setEffects(target.key) { $0 = SceneEffects() }
                })
            }
        }
        submenu.addItem(.separator())
        submenu.addItem(ActionItem("Animacje reagują na kursor", checked: engine.config.cursorInteraction) { [weak self] in
            guard let self else { return }
            self.engine.setCursorInteraction(!self.engine.config.cursorInteraction)
        })
        submenu.addItem(ActionItem("Dokładniej w Ustawieniach…") {
            MainActor.assumeIsolated { SettingsWindowController.shared.show() }
        })
        item.submenu = submenu
        return item
    }

    private func overlayItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Nakładki", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let overlay = engine.config.overlay
        submenu.addItem(ActionItem("Zegar i data", checked: overlay.clock) { [weak self] in
            self?.engine.setOverlay { $0.clock.toggle() }
        })
        submenu.addItem(ActionItem("Pogoda", checked: overlay.weather) { [weak self] in
            self?.engine.setOverlay { $0.weather.toggle() }
        })
        if overlay.weather {
            let weather = MainActor.assumeIsolated { WeatherService.shared }
            let status = NSMenuItem(title: "   " + MainActor.assumeIsolated { weather.menuStatus }, action: nil, keyEquivalent: "")
            status.isEnabled = false
            submenu.addItem(status)
            if MainActor.assumeIsolated({ weather.state == .denied }) {
                submenu.addItem(ActionItem("   Włącz lokalizację dla Scenki…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                        NSWorkspace.shared.open(url)
                    }
                })
            }
        }
        submenu.addItem(.separator())

        let places: [(OverlaySettings.Position, String)] = [
            (.bottomLeft, "Lewy dolny róg"), (.topLeft, "Lewy górny róg"), (.topCenter, "Środek u góry"),
            (.topRight, "Prawy górny róg"), (.bottomRight, "Prawy dolny róg"),
        ]
        let placeItem = NSMenuItem(title: "Położenie", action: nil, keyEquivalent: "")
        let placeMenu = NSMenu()
        for (position, title) in places {
            placeMenu.addItem(ActionItem(title, checked: overlay.position == position) { [weak self] in
                self?.engine.setOverlay { $0.position = position }
            })
        }
        placeItem.submenu = placeMenu
        submenu.addItem(placeItem)

        let styles: [(OverlaySettings.Style, String)] = [
            (.scene, "Według sceny"), (.matrix, "Jak w Matrixie"), (.system, "Systemowy"),
        ]
        let styleItem = NSMenuItem(title: "Styl", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        for (style, title) in styles {
            styleMenu.addItem(ActionItem(title, checked: overlay.style == style) { [weak self] in
                self?.engine.setOverlay { $0.style = style }
            })
        }
        styleItem.submenu = styleMenu
        submenu.addItem(styleItem)

        item.submenu = submenu
        return item
    }

    private func energyItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Energia", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let energy = engine.config.energy
        submenu.addItem(ActionItem("Wstrzymuj, gdy pulpit jest zasłonięty", checked: energy.pauseWhenHidden) { [weak self] in
            self?.engine.updateEnergy { $0.pauseWhenHidden.toggle() }
        })
        submenu.addItem(ActionItem("Wstrzymuj na baterii", checked: energy.pauseOnBattery) { [weak self] in
            self?.engine.updateEnergy { $0.pauseOnBattery.toggle() }
        })
        submenu.addItem(ActionItem("Wstrzymuj w trybie niskiego zużycia energii", checked: energy.pauseOnLowPower) { [weak self] in
            self?.engine.updateEnergy { $0.pauseOnLowPower.toggle() }
        })
        submenu.addItem(ActionItem("Wstrzymuj przy wysokiej temperaturze", checked: energy.pauseOnThermalPressure) { [weak self] in
            self?.engine.updateEnergy { $0.pauseOnThermalPressure.toggle() }
        })
        submenu.addItem(ActionItem("30 kl./s na baterii", checked: energy.reduceFPSOnBattery) { [weak self] in
            self?.engine.updateEnergy { $0.reduceFPSOnBattery.toggle() }
        })
        submenu.addItem(ActionItem("Graj przy zablokowanym ekranie (pulpit zdalny)", checked: energy.playWhenLocked) { [weak self] in
            self?.engine.updateEnergy { $0.playWhenLocked.toggle() }
        })
        submenu.addItem(.separator())
        for fps in [30, 60] {
            submenu.addItem(ActionItem("Płynność: \(fps) kl./s", checked: engine.config.smoothFPS == fps) { [weak self] in
                self?.engine.setSmoothFPS(fps)
            })
        }
        item.submenu = submenu
        return item
    }
}
