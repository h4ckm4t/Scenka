import AppKit
import Foundation
import ImageIO

/// A wallpaper the Scenka app offers to the system (an entry of `wallpapers.json`).
struct WallpaperItem: Codable, Equatable {
    struct Fit: Codable, Equatable {
        var mode = "fill"
        var anchorX = 0.5
        var anchorY = 0.5
    }

    var id: String
    var title: String
    var video: String
    var thumbnail: String?
    var fit = Fit()

    var videoURL: URL? {
        FileManager.default.fileExists(atPath: video) ? URL(fileURLWithPath: video) : nil
    }
}

private struct WallpaperIndex: Codable {
    var version: Int
    var items: [WallpaperItem]
}

/// The list the app writes to `~/Library/Application Support/Scenka/wallpapers.json`
/// (readable here thanks to the sandbox exception), reloaded on the app's
/// Darwin notification.
final class WallpaperLibrary: @unchecked Sendable {
    static let shared = WallpaperLibrary()
    static let notification = "local.scenka.wallpapers-changed"

    /// The real home folder: inside the sandbox NSHomeDirectory() is the container.
    static let realHome: String = {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }()

    static var indexFile: URL {
        URL(fileURLWithPath: realHome).appendingPathComponent("Library/Application Support/Scenka/wallpapers.json")
    }

    private let lock = NSLock()
    private var storage: [WallpaperItem] = []
    private var stills: [String: CGImage] = [:]
    private var token: Int32 = 0

    var items: [WallpaperItem] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    func reload() {
        var loaded: [WallpaperItem] = []
        if let data = try? Data(contentsOf: Self.indexFile),
           let index = try? JSONDecoder().decode(WallpaperIndex.self, from: data) {
            loaded = index.items.filter { $0.videoURL != nil }
        } else {
            extLog("Brak listy tapet (Scenka/wallpapers.json)")
        }
        lock.lock()
        storage = loaded
        stills = [:]
        lock.unlock()
    }

    /// The chosen wallpaper; the first one when it is gone (e.g. deleted in Scenka).
    func item(_ id: String?) -> WallpaperItem? {
        let all = items
        if let id, let found = all.first(where: { $0.id == id }) { return found }
        if let id { extLog("Brak tapety \(id), pokazuję pierwszą z listy") }
        return all.first
    }

    func observeChanges() {
        notify_register_dispatch(Self.notification, &token, DispatchQueue.global(qos: .utility)) { [weak self] _ in
            self?.reload()
            extLog("Lista tapet zmieniona: \(self?.items.count ?? 0)")
            SettingsPush.push()
            // "Jak na pulpicie" follows the app: a surface showing an item that
            // now has another video, fit or still shows it again.
            Surfaces.refreshAll()
        }
    }

    /// The item's still picture (its thumbnail), decoded once.
    func stillImage(for item: WallpaperItem) -> CGImage? {
        lock.lock()
        if let cached = stills[item.id] { lock.unlock(); return cached }
        lock.unlock()
        guard let path = item.thumbnail,
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        lock.lock()
        stills[item.id] = image
        lock.unlock()
        return image
    }

    /// A copy of the thumbnail in our container, where System Settings can read it.
    func settingsThumbnail(for item: WallpaperItem) -> URL? {
        guard let path = item.thumbnail else { return nil }
        let source = URL(fileURLWithPath: path)
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date else { return nil }
        let folder = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Thumbnails", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = item.id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let target = folder.appendingPathComponent("\(String(safe))-\(Int(modified.timeIntervalSince1970)).\(source.pathExtension.isEmpty ? "jpg" : source.pathExtension)")
        if !fm.fileExists(atPath: target.path) {
            do {
                try fm.copyItem(at: source, to: target)
            } catch {
                extLog("Miniatura \(item.id): \(error.localizedDescription)")
                return nil
            }
        }
        return target
    }
}
