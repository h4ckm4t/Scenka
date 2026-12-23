import AppKit
import ExtensionFoundation
import Foundation

/// Scenka's wallpaper extension. WallpaperAgent (the system process behind
/// the desktop picture, the lock screen and the screen saver) starts it when a
/// Scenka wallpaper is chosen in System Settings › Wallpaper.
@main
final class ScenkaWallpaperExtension: NSObject, AppExtension {
    override required init() {
        super.init()
        let path = "/System/Library/PrivateFrameworks/WallpaperExtensionKit.framework/WallpaperExtensionKit"
        if dlopen(path, RTLD_LAZY) != nil {
            extLog("Start (pid \(getpid())): WallpaperExtensionKit załadowany")
            let missing = ["WallpaperRemoteContextXPC", "WallpaperSnapshotXPC", "WallpaperCreationRequestXPC",
                           "WallpaperSettingsViewModelsXPC", "WallpaperIDXPC"].filter { NSClassFromString($0) == nil }
            if !missing.isEmpty { extLog("Brak klas: \(missing.joined(separator: ", "))") }
            SnapshotEncoding.install()
            WallpaperLibrary.shared.reload()
            WallpaperLibrary.shared.observeChanges()
            DesktopCover.shared.start()
        } else {
            extLog("dlopen nie powiódł się: \(dlerror().map { String(cString: $0) } ?? "?")")
        }
    }

    var configuration: some AppExtensionConfiguration {
        XPCConfig()
    }
}
