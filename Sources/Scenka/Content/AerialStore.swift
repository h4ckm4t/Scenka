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

    static let systemFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials", isDirectory: true)
    static var cacheFolder: URL { Paths.cache.appendingPathComponent("Aerials", isDirectory: true) }

    /// Downloads in progress: shotID → 0…1 (main thread).
    private(set) var downloads: [String: Double] = [:]
    /// Called on the main thread when a download progresses, ends or fails.
    var onChange: (() -> Void)?
    /// Posted on the main thread when a video has been downloaded.
    static let didDownload = Notification.Name("local.scenka.aerial-downloaded")

    private var manifestCache: [String: Asset]?
    private var waiters: [String: [(URL?) -> Void]] = [:]
    private var taskShots: [Int: String] = [:]
    private var lastReported: [String: Double] = [:]
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)

    /// Assets from the system manifest, by shotID.
    var manifest: [String: Asset] {
        if let manifestCache { return manifestCache }
        var result: [String: Asset] = [:]
        let file = Self.systemFolder.appendingPathComponent("manifest/entries.json")
        if let data = try? Data(contentsOf: file),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let assets = json["assets"] as? [[String: Any]] {
            for asset in assets {
                guard let shot = asset["shotID"] as? String, let id = asset["id"] as? String,
                      let link = asset["url-4K-SDR-240FPS"] as? String, let url = URL(string: link) else { continue }
                result[shot] = Asset(shotID: shot, assetID: id, name: asset["accessibilityLabel"] as? String ?? shot, url: url)
            }
        }
        manifestCache = result
        return result
    }

    /// The video on disk, if there is one.
    func localFile(_ shotID: String) -> URL? {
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
        onChange?()
    }

    // MARK: - URLSessionDownloadDelegate (main queue)

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let shot = taskShots[downloadTask.taskIdentifier], totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        downloads[shot] = fraction
        if fraction - (lastReported[shot] ?? 0) >= 0.01 {
            lastReported[shot] = fraction
            onChange?()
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
        onChange?()
    }
}
