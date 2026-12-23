import AppKit
import ScenkaCore

/// The standard About panel with author, contact, license and credits.
enum AboutPanel {
    static func show() {
        let body = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let bold = NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.paragraphSpacing = 4

        let text = NSMutableAttributedString()
        func add(_ string: String, font: NSFont = body, link: URL? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font, .paragraphStyle: center, .foregroundColor: NSColor.labelColor,
            ]
            if let link { attributes[.link] = link }
            text.append(NSAttributedString(string: string, attributes: attributes))
        }

        add("Animowane tapety dla macOS\n\n")
        add("Autor: ", font: bold)
        add("\(AppInfo.author)\n")
        add("Kontakt: ", font: bold)
        add(AppInfo.email, link: URL(string: "mailto:\(AppInfo.email)"))
        add("\n")
        add("Licencja: ", font: bold)
        add("\(AppInfo.license) (otwarta)\n\n")
        add("Wykorzystuje:\n", font: bold)
        add("Matrix WebGL: Rezmason/matrix (MIT)\n", link: URL(string: "https://github.com/Rezmason/matrix"))
        add("Pomysły: Aerial, Wallnetic, Muro, LiveWallpaperMacOS")

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: AppInfo.name,
            .applicationVersion: AppInfo.version,
            .version: "",
            .credits: text,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "© \(AppInfo.year) \(AppInfo.author) · licencja \(AppInfo.license)",
        ])
    }
}
