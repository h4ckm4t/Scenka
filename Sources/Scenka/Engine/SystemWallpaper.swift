import AppKit
import notify
import os
import ScenkaCore

/// The link with Scenka's wallpaper extension, which plays video scenes in
/// System Settings › Wallpaper, on the lock screen and as the screen saver.
///
/// The extension runs sandboxed inside the system's WallpaperAgent. It reads
/// the list of wallpapers from `wallpapers.json` (written here) and gets two
/// Darwin notifications: the list changed, and whether Scenka's own desktop
/// windows are up (the state holds the app's process id, 0 when they are not).
enum SystemWallpaper {
    static var indexFile: URL { Paths.appSupport.appendingPathComponent("wallpapers.json") }
    static let listChanged = "local.scenka.wallpapers-changed"
    static let desktopWindow = "local.scenka.desktop-window"

    private struct Index: Codable {
        var version = 1
        var items: [Item]
    }

    /// The desktop's scene as a video file, for the "Jak na pulpicie" wallpaper.
    struct Current {
        let title: String
        let video: URL
        let still: URL?
        let fit: SceneFit
    }

    static let currentID = "current"
    /// The last "Jak na pulpicie" item: kept while the new scene has no video yet
    /// (a Metal scene still recording, a web page, a live stream).
    private static var lastCurrent: Item?

    private struct Item: Codable, Equatable {
        var id: String
        var title: String
        var video: String
        var thumbnail: String?
        var fit: Fit
    }

    private struct Fit: Codable, Equatable {
        var mode: String
        var anchorX: Double
        var anchorY: Double

        init(_ fit: SceneFit) {
            mode = fit.mode.rawValue
            anchorX = fit.anchorX
            anchorY = fit.anchorY
        }
    }

    /// Writes the list of video scenes that have their file on disk, and tells
    /// the extension when it changed.
    /// The video file of a user scene: its own file, or the copy on disk of a
    /// video played from the network. Nil for live streams and missing files.
    static func videoFile(of pkg: ScenePackage) -> URL? {
        switch pkg.manifest.kind {
        case .video:
            guard let video = pkg.entryURL, FileManager.default.fileExists(atPath: video.path) else { return nil }
            return video
        case .stream where !pkg.manifest.isLiveStream:
            return StreamCache.file(for: pkg.id)
        default:
            return nil
        }
    }

    static func updateIndex(library: SceneLibrary, fitOverrides: [String: SceneFit], current: Current?) {
        let fm = FileManager.default
        var items: [Item] = []
        if lastCurrent == nil, let data = try? Data(contentsOf: indexFile),
           let old = try? JSONDecoder().decode(Index.self, from: data) {
            lastCurrent = old.items.first { $0.id == currentID && fm.fileExists(atPath: $0.video) }
        }
        if let current {
            lastCurrent = Item(id: currentID, title: "Jak na pulpicie: \(current.title)", video: current.video.path,
                               thumbnail: current.still?.path, fit: Fit(current.fit))
        }
        if let lastCurrent, fm.fileExists(atPath: lastCurrent.video) { items.append(lastCurrent) }

        for pkg in library.scenes where pkg.manifest.kind == .video || pkg.manifest.kind == .stream {
            let fit = Fit(fitOverrides[pkg.id] ?? pkg.manifest.fit ?? SceneFit())
            if pkg.manifest.source?.type == "aerial" {
                // Apple's films: every one on disk is a wallpaper of its own. The
                // presets keep their ids, so a choice made in System Settings survives.
                let store = AerialStore.shared
                var presetIDs: [String: String] = [:]
                var shots: [String] = []
                for preset in pkg.presets {
                    guard case .string(let shot)? = preset.values?["asset"] else { continue }
                    presetIDs[shot] = preset.id
                    shots.append(shot)
                }
                shots += store.catalog.map(\.shotID).filter { presetIDs[$0] == nil }
                for shot in shots {
                    guard let file = store.localFile(shot) else { continue }
                    let still = store.poster(shot) ?? store.thumbnail(shot)
                    items.append(Item(id: "\(pkg.id)/\(presetIDs[shot] ?? shot)", title: store.name(shot), video: file.path,
                                      thumbnail: still?.path, fit: fit))
                }
                continue
            }
            // Only files the sandboxed extension may read (Scenka's own folder).
            guard !pkg.isBundled, let video = videoFile(of: pkg) else { continue }
            let thumbnail = pkg.manifest.thumbnail.map { pkg.url(for: $0) }.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            items.append(Item(id: pkg.id, title: pkg.title, video: video.path, thumbnail: thumbnail?.path, fit: fit))
        }

        // Animations recorded into loops (Matrix, Soft Motion…).
        for pkg in library.scenes where SceneBaker.canRecord(pkg) {
            let presets: [ScenePreset?] = pkg.presets.isEmpty ? [nil] : pkg.presets
            for preset in presets {
                let job = SceneBaker.Job(sceneID: pkg.id, presetID: preset?.id ?? pkg.defaultPresetID ?? "default")
                guard let loop = MainActor.assumeIsolated({ SceneBaker.shared.loop(job) }) else { continue }
                let title = preset.map { "\(pkg.title) · \($0.title)" } ?? pkg.title
                items.append(Item(id: "baked/\(job.sceneID)/\(job.presetID)", title: title, video: loop.video.path,
                                  thumbnail: loop.still?.path, fit: Fit(SceneFit())))
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(Index(items: items)) else { return }
        if (try? Data(contentsOf: indexFile)) == data { return }
        do {
            try data.write(to: indexFile, options: .atomic)
        } catch {
            Log.engine.error("Lista tapet systemowych: \(error.localizedDescription, privacy: .public)")
            return
        }
        notify_post(listChanged)
        Log.engine.info("Lista tapet systemowych: \(items.count, privacy: .public) (\(items.map(\.title).joined(separator: ", "), privacy: .private))")
    }

    private static var desktopToken: Int32 = -1
    private static var publishedPID: UInt64 = .max

    /// Tells the extension whether Scenka's windows cover the desktop.
    static func publishDesktopWindows(_ shown: Bool) {
        if desktopToken < 0 {
            var token: Int32 = 0
            guard notify_register_check(desktopWindow, &token) == NOTIFY_STATUS_OK else { return }
            desktopToken = token
        }
        let value: UInt64 = shown ? UInt64(getpid()) : 0
        guard value != publishedPID else { return }
        publishedPID = value
        notify_set_state(desktopToken, value)
        notify_post(desktopWindow)
    }
}
