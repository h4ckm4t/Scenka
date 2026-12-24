import AppKit
import ScenkaCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var engine: WallpaperEngine?
    private var statusMenu: StatusMenuController?
    /// Links that arrived before the engine started (the app launched by a link).
    private var pendingURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Paths.ensureDirectories()
        let engine = WallpaperEngine()
        self.engine = engine
        statusMenu = StatusMenuController(engine: engine)
        MainActor.assumeIsolated {
            MainMenu.install()
            ImportWindowController.shared.engine = engine
            LibraryWindowController.shared.engine = engine
            ShadertoyWindowController.shared.engine = engine
            SettingsWindowController.shared.engine = engine
            SceneThumbnails.shared.library = engine.library
            SceneBaker.shared.library = engine.library
        }
        engine.start()
        SingleInstance.listen { LibraryWindowController.shared.show() }
        ExtensionUpdate.refreshAgentIfNeeded()
        Log.app.info("Scenka uruchomiona, scen: \(engine.library.scenes.count, privacy: .public)")

        for url in pendingURLs { URLCommands.handle(url, engine: engine) }
        pendingURLs.removeAll()
    }

    /// Started again from Finder or Spotlight while running: there is no Dock
    /// icon or window to come forward, so show the library.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated { LibraryWindowController.shared.show() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.shutdown()
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: text) else { return }
        if let engine {
            URLCommands.handle(url, engine: engine)
        } else {
            pendingURLs.append(url)
        }
    }
}
