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
    func menuDidClose(_ menu: NSMenu) { menuIsOpen = false }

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
        let sharedTitle = title(of: shared)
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
                let item = NSMenuItem(title: "\(display.name): \(title(of: display.selection))", action: nil, keyEquivalent: "")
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
        menu.addItem(energyItem())

        menu.addItem(.separator())
        menu.addItem(ActionItem("Dodaj z YouTube…", key: "i") {
            MainActor.assumeIsolated { ImportWindowController.shared.show() }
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

    private func title(of selection: SceneSelection?) -> String {
        guard let selection, let pkg = engine.library.scene(id: selection.sceneID) else { return "—" }
        if let preset = pkg.preset(selection.presetID ?? pkg.defaultPresetID), pkg.presets.count > 1 {
            return "\(pkg.title) · \(preset.title)"
        }
        return pkg.title
    }

    /// Scene list; a scene with presets gets a submenu.
    private func addSceneItems(to menu: NSMenu, current: SceneSelection?, displayUUID: String?) {
        for pkg in engine.library.scenes {
            let isCurrent = current?.sceneID == pkg.id
            if pkg.presets.count > 1 {
                let item = NSMenuItem(title: pkg.title, action: nil, keyEquivalent: "")
                item.state = isCurrent ? .on : .off
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                let currentPreset = current?.presetID ?? pkg.defaultPresetID
                for preset in pkg.presets {
                    submenu.addItem(ActionItem(preset.title, checked: isCurrent && currentPreset == preset.id) { [weak self] in
                        self?.engine.setScene(pkg.id, preset: preset.id, displayUUID: displayUUID)
                    })
                }
                item.submenu = submenu
                menu.addItem(item)
            } else {
                menu.addItem(ActionItem(pkg.title, checked: isCurrent) { [weak self] in
                    self?.engine.setScene(pkg.id, preset: pkg.defaultPresetID, displayUUID: displayUUID)
                })
            }
        }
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
