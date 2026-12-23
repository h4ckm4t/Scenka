import Foundation
import os
import VideoToolbox

/// Copies of ordinary videos played from the network (`stream` scenes with
/// `live: false`). While the scene streams, yt-dlp saves the same video as an
/// MP4 file the system decodes in hardware: AV1 up to 4K where the Mac has an
/// AV1 decoder (M3 and later), else H.264 up to 1080p. Later loops, offline
/// use and the lock screen then play from disk. When the folder outgrows its
/// limit, the copies used longest ago go first.
@MainActor
public final class StreamCache {
    public static let shared = StreamCache()
    /// Posted with the scene id as `object` whenever a copy starts, progresses, ends or goes.
    public nonisolated static let changed = Notification.Name("local.scenka.stream-cache-changed")

    public enum State: Equatable, Sendable {
        case none
        case downloading(Double)
        case ready
        /// Bigger than half the limit, so the scene keeps playing from the network.
        case tooLarge
        case failed
    }

    /// Size limit of the whole folder.
    public var limitBytes: Int64 = 20 * 1024 * 1024 * 1024

    public nonisolated static var folder: URL { Paths.cache.appendingPathComponent("Streams", isDirectory: true) }

    private struct Job {
        let id: String
        let page: String
        let maxHeight: Int
    }

    private var states: [String: State] = [:]
    private var queue: [Job] = []
    private var running: (id: String, task: Task<Void, Never>)?
    private var lastPost = Date.distantPast

    /// The finished copy of a scene, if there is one.
    public nonisolated static func file(for id: String) -> URL? {
        let url = folder.appendingPathComponent("\(id).mp4")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func state(for id: String) -> State {
        if Self.file(for: id) != nil { return .ready }
        return states[id] ?? .none
    }

    /// Starts copying a scene's video unless it is already on disk or on its way.
    /// `maxHeight`: the tallest display in pixels (the copy is at most 2160 p).
    public func ensure(id: String, page: String, maxHeight: Int) {
        guard Self.file(for: id) == nil, running?.id != id, !queue.contains(where: { $0.id == id }) else { return }
        if case .tooLarge? = states[id] { return }
        queue.append(Job(id: id, page: page, maxHeight: maxHeight))
        states[id] = .downloading(0)
        post(id)
        startNext()
    }

    /// Marks a copy as just used, so it is among the last to go.
    public func touch(_ id: String) {
        guard let file = Self.file(for: id) else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    /// Removes a scene's copy (and stops copying it).
    public func remove(_ id: String) {
        queue.removeAll { $0.id == id }
        if running?.id == id { running?.task.cancel() }
        removeFiles(of: id)
        states[id] = nil
        post(id)
    }

    /// Removes copies whose scenes are gone.
    public func prune(keeping ids: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        let orphans = Set(files.map { Self.sceneID(of: $0) }).subtracting(ids)
        for id in orphans where running?.id != id { remove(id) }
    }

    /// After the limit went down: drop the copies used longest ago until the rest fits.
    public func trim() {
        evict(keeping: running?.id ?? "")
    }

    /// Bytes on disk, for the menu.
    public var totalBytes: Int64 {
        Self.entries().reduce(0) { $0 + $1.size }
    }

    // MARK: - Work

    private func startNext() {
        guard running == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        let maxBytes = limitBytes / 2
        let task = Task { [weak self] in
            let result = await Self.download(job, maxBytes: maxBytes) { fraction in
                Task { @MainActor in self?.progress(job.id, fraction) }
            }
            self?.finish(job.id, result)
        }
        running = (job.id, task)
    }

    private func progress(_ id: String, _ fraction: Double) {
        guard running?.id == id else { return }
        states[id] = .downloading(fraction)
        // A few updates a second are plenty for a progress line.
        if Date().timeIntervalSince(lastPost) > 0.5 { post(id) }
    }

    private func finish(_ id: String, _ result: DownloadResult) {
        running = nil
        switch result {
        case .done(let bytes):
            states[id] = .ready
            cacheLog.info("Zapisano na dysku: \(id, privacy: .public), \(bytes / 1_048_576) MB")
            evict(keeping: id)
        case .tooLarge:
            states[id] = .tooLarge
            cacheLog.info("Za duży na dysk (limit \(self.limitBytes / 2 / 1_048_576) MB): \(id, privacy: .public), gra z sieci")
        case .failed(let reason):
            states[id] = .failed
            removeFiles(of: id)
            cacheLog.error("Zapis na dysk nieudany: \(id, privacy: .public): \(reason, privacy: .public)")
        }
        post(id)
        startNext()
    }

    /// Deletes the copies used longest ago until the folder fits its limit.
    private func evict(keeping keep: String) {
        var entries = Self.entries().sorted { $0.used < $1.used }
        var total = entries.reduce(0) { $0 + $1.size }
        while total > limitBytes, let oldest = entries.first {
            entries.removeFirst()
            let id = Self.sceneID(of: oldest.url)
            guard id != keep else { continue }
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
            cacheLog.info("Usunięto z dysku (limit): \(id, privacy: .public)")
            post(id)
        }
    }

    private func removeFiles(of id: String) {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where Self.sceneID(of: file) == id { try? FileManager.default.removeItem(at: file) }
    }

    private func post(_ id: String) {
        lastPost = Date()
        NotificationCenter.default.post(name: Self.changed, object: id)
    }

    // MARK: - Files

    private nonisolated static func sceneID(of file: URL) -> String {
        // `<id>.mp4`, `<id>.mp4.part`, `<id>.f401.mp4.part`…
        String(file.lastPathComponent.split(separator: ".").first ?? "")
    }

    private nonisolated static func entries() -> [(url: URL, size: Int64, used: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return files.filter { $0.pathExtension == "mp4" }.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
    }

    // MARK: - yt-dlp

    enum DownloadResult: Sendable {
        case done(Int64)
        case tooLarge
        case failed(String)
    }

    /// AV1 where the Mac decodes it in hardware, else H.264; MP4 only, so
    /// AVFoundation (and the lock screen extension) can play the file.
    nonisolated static func formatSelector(maxHeight: Int) -> String {
        let height = min(max(maxHeight, 720), 2160)
        let h264 = "bv[ext=mp4][vcodec^=avc1][height<=\(min(height, 1080))]"
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) {
            return "bv[ext=mp4][vcodec^=av01][height<=\(height)]/\(h264)/b[ext=mp4]"
        }
        return "\(h264)/b[ext=mp4]"
    }

    private nonisolated static func download(_ job: Job, maxBytes: Int64,
                                             progress: @escaping @Sendable (Double) -> Void) async -> DownloadResult {
        guard WebLink.isWeb(job.page) else { return .failed("to nie jest link http(s)") }
        guard let ytDlp = ExternalTools.locate().ytDlp else { return .failed("brak yt-dlp") }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tooLarge = OSAllocatedUnfairLock(initialState: false)
        let output: ProcessRunner.Output
        do {
            output = try await ProcessRunner.run(ytDlp, [
                "--no-playlist", "--no-warnings", "--newline", "--no-mtime",
                "-f", formatSelector(maxHeight: job.maxHeight),
                "--max-filesize", String(maxBytes),
                "--progress-template",
                "download:SCENKA %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
                "-o", folder.appendingPathComponent("\(job.id).%(ext)s").path,
                "--", job.page,
            ], captureStdout: false) { line, _ in
                if line.contains("max-filesize") { tooLarge.withLock { $0 = true } }
                guard line.hasPrefix("SCENKA ") else { return }
                let parts = line.split(separator: " ").dropFirst().map { Double($0) }
                guard let done = parts.first ?? nil else { return }
                let total = (parts.count > 1 ? parts[1] : nil) ?? (parts.count > 2 ? parts[2] : nil)
                if let total, total > 0 { progress(min(1, done / total)) }
            }
        } catch {
            return .failed(error.localizedDescription)
        }
        if let file = file(for: job.id) {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
            return .done(Int64(size))
        }
        if tooLarge.withLock({ $0 }) { return .tooLarge }
        return .failed(output.status == 0 ? "brak pliku" : output.stderrTail)
    }
}

let cacheLog = Logger(subsystem: "local.scenka.app", category: "cache")
