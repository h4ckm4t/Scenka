import Foundation

/// Where Scenka keeps its files.
public enum Paths {
    /// `~/Library/Application Support/Scenka`
    public static let appSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Scenka", isDirectory: true)
    }()

    /// User scenes: each scene is a subfolder containing `scene.json`.
    public static var userScenes: URL { appSupport.appendingPathComponent("Scenes", isDirectory: true) }
    public static var cache: URL { appSupport.appendingPathComponent("Cache", isDirectory: true) }
    public static var snapshots: URL { cache.appendingPathComponent("Snapshots", isDirectory: true) }
    /// Videos downloaded from wallpaper sites, until they are imported.
    public static var downloads: URL { cache.appendingPathComponent("Downloads", isDirectory: true) }
    /// Pixabay search results, kept for 24 hours as Pixabay's terms ask.
    public static var pixabay: URL { cache.appendingPathComponent("Pixabay", isDirectory: true) }
    public static var configFile: URL { appSupport.appendingPathComponent("config.json") }

    /// Scenes bundled with the app (`Contents/Resources/Scenes`). During
    /// development they can be pointed elsewhere with the `SCENKA_RESOURCES`
    /// environment variable (a folder containing `Scenes/`).
    public static var bundledScenes: URL? {
        if let override = ProcessInfo.processInfo.environment["SCENKA_RESOURCES"] {
            return URL(fileURLWithPath: override).appendingPathComponent("Scenes", isDirectory: true)
        }
        return Bundle.main.resourceURL?.appendingPathComponent("Scenes", isDirectory: true)
    }

    public static func ensureDirectories() {
        for dir in [appSupport, userScenes, cache, snapshots] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
