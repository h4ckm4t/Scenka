import AVFoundation
import Foundation
import ScenkaCore

/// Apple's aerial videos, as in Aerial: the list comes from the manifest that
/// macOS keeps on disk, and a video is downloaded from Apple's servers the
/// first time it is chosen. Videos macOS has already downloaded itself are
/// used as they are. The original 240 fps files play directly: the system
/// decodes only the frames it shows, so they cost no more than 60 fps.
final class AerialStore: NSObject, URLSessionDownloadDelegate {
    static let shared = AerialStore()

    struct Asset {
        let shotID: String
        let assetID: String
        let name: String
        let url: URL
    }

    /// A film from the system catalog, with its name in Polish and Apple's category.
    struct CatalogEntry: Hashable {
        let shotID: String
        let name: String
        let group: String
        let groupOrder: Int
        let subgroupOrder: Int
        let order: Int
        let url: URL
    }

    static let systemFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials", isDirectory: true)
    static var cacheFolder: URL { Paths.cache.appendingPathComponent("Aerials", isDirectory: true) }

    /// Shot ids look like `HK_B005_C011`. Anything else (e.g. `../` from a
    /// `scenka://set?shot=` link) never becomes part of a file path.
    nonisolated static func isShotID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    /// Downloads in progress: shotID → 0…1 (main thread).
    private(set) var downloads: [String: Double] = [:]
    /// Called on the main thread when a download progresses, ends or fails.
    var onChange: (() -> Void)?
    /// Posted on the main thread when a video has been downloaded or removed.
    static let didDownload = Notification.Name("local.scenka.aerial-downloaded")
    /// Posted on the main thread whenever `onChange` runs (progress included).
    static let changed = Notification.Name("local.scenka.aerials-changed")

    private var manifestCache: [String: Asset]?
    private var catalogCache: [CatalogEntry]?
    private var waiters: [String: [(URL?) -> Void]] = [:]
    private var taskShots: [Int: String] = [:]
    private var lastReported: [String: Double] = [:]
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)

    /// Assets from the system manifest, by shotID.
    var manifest: [String: Asset] {
        if manifestCache == nil { loadCatalog() }
        return manifestCache ?? [:]
    }

    /// Every film in the system catalog, in Apple's order (category, place, film).
    var catalog: [CatalogEntry] {
        if catalogCache == nil { loadCatalog() }
        return catalogCache ?? []
    }

    /// Category names that read better than the system's Polish ones ("Poziome" for landscapes).
    private static let groupNames = [
        "AerialCategoryLandscapes": "Krajobrazy",
        "AerialCategoryCities": "Miasta",
        "AerialCategoryUnderwater": "Pod wodą",
        "AerialCategorySpace": "Ziemia z kosmosu",
        "AerialCategoryMac": "Mac",
    ]

    private func loadCatalog() {
        var assetsByShot: [String: Asset] = [:]
        var entries: [CatalogEntry] = []
        let strings = Self.localizedStrings()
        let file = Self.systemFolder.appendingPathComponent("manifest/entries.json")
        if let data = try? Data(contentsOf: file),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let assets = json["assets"] as? [[String: Any]] {
            var groups: [String: (title: String, order: Int)] = [:]
            var subgroups: [String: Int] = [:]
            for category in json["categories"] as? [[String: Any]] ?? [] {
                guard let id = category["id"] as? String else { continue }
                let key = category["localizedNameKey"] as? String ?? ""
                groups[id] = (Self.groupNames[key] ?? strings[key] ?? key, category["preferredOrder"] as? Int ?? 99)
                for sub in category["subcategories"] as? [[String: Any]] ?? [] {
                    if let subID = sub["id"] as? String { subgroups[subID] = sub["preferredOrder"] as? Int ?? 99 }
                }
            }
            for asset in assets {
                guard let shot = asset["shotID"] as? String, let id = asset["id"] as? String,
                      let link = asset["url-4K-SDR-240FPS"] as? String, let url = URL(string: link) else { continue }
                let label = asset["accessibilityLabel"] as? String ?? shot
                let name = (asset["localizedNameKey"] as? String).flatMap { strings[$0] } ?? label
                assetsByShot[shot] = Asset(shotID: shot, assetID: id, name: name, url: url)
                let group = (asset["categories"] as? [String])?.first.flatMap { groups[$0] } ?? ("Inne", 99)
                let subgroup = (asset["subcategories"] as? [String])?.first.flatMap { subgroups[$0] } ?? 99
                entries.append(CatalogEntry(shotID: shot, name: name, group: group.title, groupOrder: group.order,
                                            subgroupOrder: subgroup, order: asset["preferredOrder"] as? Int ?? 999, url: url))
            }
        }
        entries.sort { ($0.groupOrder, $0.subgroupOrder, $0.order, $0.name) < ($1.groupOrder, $1.subgroupOrder, $1.order, $1.name) }
        manifestCache = assetsByShot
        catalogCache = entries
    }

    /// The film names macOS ships with the catalog: Polish (the app speaks Polish), else English.
    private static func localizedStrings() -> [String: String] {
        let file = systemFolder.appendingPathComponent(
            "manifest/TVIdleScreenStrings.bundle/Contents/Resources/Localizable.nocache.loctable")
        guard let data = try? Data(contentsOf: file),
              let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        for language in ["pl", "en"] {
            if let strings = table[language] as? [String: String] { return strings }
        }
        return [:]
    }

    /// The downloaded file in Scenka's cache (the one "Usuń pobrany film" removes).
    func ownFile(_ shotID: String) -> URL? {
        guard Self.isShotID(shotID) else { return nil }
        let own = Self.cacheFolder.appendingPathComponent("\(shotID).mov")
        return FileManager.default.fileExists(atPath: own.path) ? own : nil
    }

    /// Frees the disk space of a downloaded film (macOS's own copies are left alone).
    func removeDownload(_ shotID: String) {
        guard let file = ownFile(shotID) else { return }
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: Self.cacheFolder.appendingPathComponent("\(shotID).jpg"))
        Log.engine.info("Aerial \(shotID, privacy: .public): usunięty z dysku")
        NotificationCenter.default.post(name: Self.didDownload, object: self, userInfo: ["shot": shotID, "removed": true])
        notifyChange()
    }

    private func notifyChange() {
        onChange?()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// The video on disk, if there is one.
    func localFile(_ shotID: String) -> URL? {
        guard Self.isShotID(shotID) else { return nil }
        let fm = FileManager.default
        let own = Self.cacheFolder.appendingPathComponent("\(shotID).mov")
        if fm.fileExists(atPath: own.path) { return own }
        if let asset = manifest[shotID] {
            let system = Self.systemFolder.appendingPathComponent("videos/\(asset.assetID).mov")
            if let size = (try? fm.attributesOfItem(atPath: system.path))?[.size] as? Int, size > 1_000_000 {
                return system
            }
        }
        return nil
    }

    /// The still picture macOS keeps for the video.
    func thumbnail(_ shotID: String) -> URL? {
        guard let asset = manifest[shotID] else { return nil }
        let url = Self.systemFolder.appendingPathComponent("thumbnails/\(asset.assetID).png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// A sharp still from the downloaded video (`Cache/Aerials/<shot>.jpg`,
    /// 1920 px): the system's own thumbnails are only 214×130. Made once, on
    /// first use; nil while the video is not on disk.
    func poster(_ shotID: String) -> URL? {
        let target = Self.cacheFolder.appendingPathComponent("\(shotID).jpg")
        if FileManager.default.fileExists(atPath: target.path) { return target }
        guard let video = localFile(shotID) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        guard let image = try? generator.copyCGImage(at: CMTime(seconds: 12, preferredTimescale: 600), actualTime: nil),
              let destination = CGImageDestinationCreateWithURL(target as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        Log.engine.info("Aerial \(shotID, privacy: .public): miniatura \(image.width, privacy: .public)×\(image.height, privacy: .public)")
        return target
    }

    func name(_ shotID: String) -> String {
        manifest[shotID]?.name ?? shotID
    }

    /// Gets the video: from disk, or downloads it. `completion` runs on the
    /// main thread with the file, or `nil` if the download failed.
    func fetch(_ shotID: String, fallbackURL: URL?, completion: @escaping (URL?) -> Void) {
        if let file = localFile(shotID) {
            completion(file)
            return
        }
        guard Self.isShotID(shotID) else {
            completion(nil)
            return
        }
        guard let url = manifest[shotID]?.url ?? fallbackURL else {
            Log.engine.error("Aerial \(shotID, privacy: .public): brak adresu")
            completion(nil)
            return
        }
        waiters[shotID, default: []].append(completion)
        guard downloads[shotID] == nil else { return }
        try? FileManager.default.createDirectory(at: Self.cacheFolder, withIntermediateDirectories: true)
        let task = session.downloadTask(with: url)
        taskShots[task.taskIdentifier] = shotID
        downloads[shotID] = 0
        Log.engine.info("Aerial \(shotID, privacy: .public): pobieram \(url.lastPathComponent, privacy: .public)")
        task.resume()
        notifyChange()
    }

    // MARK: - URLSessionDownloadDelegate (main queue)

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let shot = taskShots[downloadTask.taskIdentifier], totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        downloads[shot] = fraction
        if fraction - (lastReported[shot] ?? 0) >= 0.01 {
            lastReported[shot] = fraction
            notifyChange()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let shot = taskShots[downloadTask.taskIdentifier] else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            Log.engine.error("Aerial \(shot, privacy: .public): HTTP \(status, privacy: .public)")
            return
        }
        // The temporary file disappears when this method returns: move it now.
        let target = Self.cacheFolder.appendingPathComponent("\(shot).mov")
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.moveItem(at: location, to: target)
        } catch {
            Log.engine.error("Aerial \(shot, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let shot = taskShots.removeValue(forKey: task.taskIdentifier) else { return }
        downloads[shot] = nil
        lastReported[shot] = nil
        let file = Self.cacheFolder.appendingPathComponent("\(shot).mov")
        let ok = error == nil && FileManager.default.fileExists(atPath: file.path)
        if let error {
            Log.engine.error("Aerial \(shot, privacy: .public): \(error.localizedDescription, privacy: .public)")
        } else if ok {
            Log.engine.info("Aerial \(shot, privacy: .public): pobrany")
            NotificationCenter.default.post(name: Self.didDownload, object: self, userInfo: ["shot": shot])
        }
        for completion in waiters.removeValue(forKey: shot) ?? [] {
            completion(ok ? file : nil)
        }
        notifyChange()
    }
}
