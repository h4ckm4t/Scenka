import AppKit

/// The app's main menu. Scenka lives in the menu bar, so this menu is never
/// shown, but text fields need it: ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z reach them only
/// through the Edit menu's shortcuts. ⌘W and ⌘M close and minimise windows.
@MainActor
enum MainMenu {
    static func install() {
        let main = NSMenu()

        let app = NSMenu(title: "Scenka")
        app.addItem(ActionItem("O Scence") { MainActor.assumeIsolated { AboutPanel.show() } })
        app.addItem(ActionItem("Ustawienia…", key: ",") { MainActor.assumeIsolated { SettingsWindowController.shared.show() } })
        app.addItem(.separator())
        app.addItem(withTitle: "Ukryj Scenkę", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        main.addItem(submenu(app))

        let edit = NSMenu(title: "Edycja")
        edit.addItem(withTitle: "Cofnij", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Ponów", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Wytnij", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopiuj", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Wklej", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Zaznacz wszystko", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(edit))

        let window = NSMenu(title: "Okno")
        window.addItem(withTitle: "Zminimalizuj", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zamknij", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu(window))

        NSApp.mainMenu = main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
