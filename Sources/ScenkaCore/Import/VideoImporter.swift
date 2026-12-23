import Foundation
import os

let importLog = Logger(subsystem: "local.scenka.app", category: "import")

/// What yt-dlp says about a link (YouTube, Vimeo and the other sites it supports).
public struct RemoteVideoInfo: Sendable, Hashable {
    public var id: String
    public var title: String
    public var uploader: String?
    /// Length in seconds; `nil` for live streams.
    public var duration: Double?
    public var width: Int?
    public var height: Int?
    public var fps: Double?
    public var isLive: Bool
    public var webpageURL: String
    /// The link as the user gave it (e.g. a channel's `/live` page, which
    /// outlives the stream's own address when the broadcast restarts).
    public var sourceLink: String = ""
    public var thumbnailURL: String?
    /// `youtube`, `vimeo`…
    public var extractor: String
    /// Direct address of the chosen video stream and the headers it needs:
    /// a fragment of a long video is cut from it without downloading the rest.
    var mediaURL: String?
    var httpHeaders: [String: String] = [:]

    public var aspect: Double? {
        guard let width, let height, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

extension RemoteVideoInfo {
    /// A video file on disk, described like a link so the import window can show it.
    public static func localFile(_ file: URL, duration: Double, width: Int?, height: Int?, fps: Double?) -> RemoteVideoInfo {
        let name = file.deletingPathExtension().lastPathComponent
        return RemoteVideoInfo(id: name, title: name, uploader: nil, duration: duration, width: width, height: height,
                               fps: fps, isLive: false, webpageURL: file.absoluteString, sourceLink: file.path,
                               thumbnailURL: nil, extractor: "file")
    }
}

/// The user's choices in the import window.
public struct ImportOptions: Sendable {
    /// Fragment start and end in seconds; `nil` = start or end of the video.
    public var start: Double?
    public var end: Double?
    public var fit = SceneFit()
    /// Crossfade at the loop point in seconds; 0 = hard cut.
    public var crossfade: Double = 1.0
    /// Scene title; `nil` = the video title.
    public var title: String?
    public var maxFPS: Double = 60
    /// Cut off black bars burnt into the video (letterbox/pillarbox).
    public var removeBars = true
    /// Where a file came from (a wallpaper site's page), instead of "file".
    public var source: SceneSource?

    public init() {}
}

public enum ImportStage: Sendable, Equatable {
    case checking
    case downloading(Double?)
    case encoding(Double?)
    case finishing

    public var label: String {
        switch self {
        case .checking: return "Sprawdzam link…"
        case .downloading(let f): return "Pobieram" + Self.percent(f)
        case .encoding(let f): return "Robię pętlę i koduję do HEVC" + Self.percent(f)
        case .finishing: return "Zapisuję scenę…"
        }
    }

    public var fraction: Double? {
        switch self {
        case .checking, .finishing: return nil
        case .downloading(let f): return f.map { $0 * 0.5 }
        case .encoding(let f): return f.map { 0.5 + $0 * 0.5 }
        }
    }

    private static func percent(_ f: Double?) -> String {
        guard let f else { return "…" }
        return " \(Int((f * 100).rounded()))%…"
    }
}

public enum ImportError: LocalizedError {
    case missingTools([String])
    case toolFailed(String, String)
    case badMetadata
    case liveNotDownloadable
    case invalidRange
    case badLink

    public var errorDescription: String? {
        switch self {
        case .missingTools(let names):
            return "Brakuje narzędzi: \(names.joined(separator: ", ")). Zainstaluj je poleceniem: brew install yt-dlp ffmpeg deno"
        case .toolFailed(let tool, let details):
            let last = details.split(separator: "\n").suffix(4).joined(separator: "\n")
            return "\(tool) zakończył się błędem.\n\(last)"
        case .badMetadata:
            return "Nie udało się odczytać informacji o filmie."
        case .liveNotDownloadable:
            return "To transmisja na żywo: dodaj ją jako transmisję, nie jako film."
        case .invalidRange:
            return "Koniec fragmentu musi być po jego początku."
        case .badLink:
            return "To nie wygląda na link (https://…)."
        }
    }
}

/// Turns a link or a file into a video scene: downloads the video (yt-dlp),
/// cuts the fragment, makes a smooth loop, encodes it to HEVC (ffmpeg,
/// VideoToolbox) and writes the scene folder.
public final class VideoImporter: Sendable {
    public let tools: ExternalTools

    /// The best SDR video stream up to 4K; audio is not needed.
    static let formatSelector = "bv*[height<=2160][dynamic_range=SDR]/bv*[height<=2160]/b[height<=2160]/b"
    /// Longer videos have a fragment cut straight from the stream.
    static let fullDownloadLimit: Double = 300

    public init(tools: ExternalTools = .locate()) {
        self.tools = tools
    }

    // MARK: - Probe

    public func probe(_ link: String) async throws -> RemoteVideoInfo {
        guard WebLink.isWeb(link) else { throw ImportError.badLink }
        guard let ytDlp = tools.ytDlp else { throw ImportError.missingTools(["yt-dlp"]) }
        let output = try await ProcessRunner.run(ytDlp, [
            "-J", "--no-playlist", "--no-warnings", "-f", Self.formatSelector, "--", link,
        ])
        guard output.status == 0, let data = output.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ImportError.toolFailed("yt-dlp", output.stderrTail)
        }
        return try Self.parse(json, link: link)
    }

    /// The video's thumbnail as a JPEG file, fetched by yt-dlp (which already
    /// has network access, unlike the app behind a strict firewall).
    public func fetchThumbnail(_ info: RemoteVideoInfo) async throws -> URL {
        guard WebLink.isWeb(info.webpageURL) else { throw ImportError.badLink }
        guard let ytDlp = tools.ytDlp else { throw ImportError.missingTools(["yt-dlp"]) }
        let folder = Paths.cache.appendingPathComponent("Thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = String(info.id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        let base = folder.appendingPathComponent("\(info.extractor)-\(safe)")
        let jpeg = base.appendingPathExtension("jpg")
        if FileManager.default.fileExists(atPath: jpeg.path) { return jpeg }
        var arguments = ["--skip-download", "--no-playlist", "--no-warnings", "--write-thumbnail",
                         "--convert-thumbnails", "jpg", "-o", base.path + ".%(ext)s"]
        if let ffmpeg = tools.ffmpeg { arguments += ["--ffmpeg-location", ffmpeg.deletingLastPathComponent().path] }
        let output = try await ProcessRunner.run(ytDlp, arguments + ["--", info.webpageURL])
        guard output.status == 0, FileManager.default.fileExists(atPath: jpeg.path) else {
            throw ImportError.toolFailed("yt-dlp", output.stderrTail)
        }
        return jpeg
    }

    static func parse(_ json: [String: Any], link: String) throws -> RemoteVideoInfo {
        guard let id = json["id"] as? String else { throw ImportError.badMetadata }
        let liveStatus = json["live_status"] as? String
        let isLive = (json["is_live"] as? Bool) == true || liveStatus == "is_live"
        var headers: [String: String] = [:]
        for (key, value) in json["http_headers"] as? [String: Any] ?? [:] {
            if let value = value as? String { headers[key] = value }
        }
        var info = RemoteVideoInfo(
            id: id,
            title: (json["title"] as? String) ?? id,
            uploader: (json["uploader"] as? String) ?? (json["channel"] as? String),
            duration: (json["duration"] as? NSNumber)?.doubleValue,
            width: (json["width"] as? NSNumber)?.intValue,
            height: (json["height"] as? NSNumber)?.intValue,
            fps: (json["fps"] as? NSNumber)?.doubleValue,
            isLive: isLive,
            webpageURL: (json["webpage_url"] as? String).flatMap { WebLink.isWeb($0) ? $0 : nil } ?? link,
            // Metadata comes from the site: only web addresses, never file:// or other schemes.
            thumbnailURL: (json["thumbnail"] as? String).flatMap { WebLink.isWeb($0) ? $0 : nil },
            extractor: ((json["extractor_key"] as? String) ?? (json["extractor"] as? String) ?? "web").lowercased(),
            mediaURL: (json["url"] as? String).flatMap { WebLink.isWeb($0) ? $0 : nil },
            httpHeaders: headers
        )
        info.sourceLink = link
        if isLive, let range = info.title.range(of: #"\s+\d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression) {
            info.title.removeSubrange(range)   // yt-dlp adds the current time to live titles
        }
        return info
    }

    /// Where a live scene keeps pointing: a channel's live page when that is
    /// what was given, else the stream's own page.
    static func streamPage(_ info: RemoteVideoInfo) -> String {
        let link = info.sourceLink.lowercased()
        if link.contains("/live") && !link.contains("watch?v=") { return info.sourceLink }
        return info.webpageURL
    }

    // MARK: - Import

    /// Imports a video from a link. Returns the new scene's folder.
    public func importVideo(
        _ info: RemoteVideoInfo,
        options: ImportOptions,
        progress: @escaping @Sendable (ImportStage) -> Void
    ) async throws -> URL {
        if info.isLive { throw ImportError.liveNotDownloadable }
        let (ytDlp, ffmpeg, ffprobe) = try requireTools()
        let work = try makeWorkFolder()
        defer { try? FileManager.default.removeItem(at: work) }

        let total = info.duration
        let start = max(0, options.start ?? 0)
        var end = options.end ?? total
        if let total, let e = end { end = min(e, total) }
        if let end, end <= start { throw ImportError.invalidRange }
        let partial = start > 0.05 || (total != nil && end != nil && end! < total! - 0.05)

        let input: EncodeInput
        if partial, let total, total > Self.fullDownloadLimit, let media = info.mediaURL, let end {
            input = EncodeInput(
                path: media, headers: info.httpHeaders, start: start, length: end - start,
                width: info.width, height: info.height, fps: info.fps
            )
        } else {
            progress(.downloading(0))
            let file = try await download(info.webpageURL, ytDlp: ytDlp, ffmpeg: ffmpeg, into: work, progress: progress)
            let probe = try await probeFile(file, ffprobe: ffprobe)
            let clipEnd = min(end ?? probe.duration, probe.duration)
            guard clipEnd > start else { throw ImportError.invalidRange }
            input = EncodeInput(
                path: file.path, headers: [:], start: start, length: clipEnd - start,
                width: probe.width, height: probe.height, fps: probe.fps
            )
        }

        let sceneID = Self.sceneID(prefix: info.extractor == "youtube" ? "yt" : info.extractor, base: info.id,
                                   range: partial ? (start, input.start + input.length) : nil)
        let folder = work.appendingPathComponent(sceneID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await encode(input, options: options, ffmpeg: ffmpeg, into: folder, progress: progress)

        progress(.finishing)
        let manifest = SceneManifest(
            schema: 1,
            id: sceneID,
            title: options.title ?? info.title,
            kind: .video,
            entry: "video.mov",
            thumbnail: "thumb.jpg",
            tags: ["film", info.extractor],
            fit: options.fit,
            source: SceneSource(
                type: info.extractor, url: info.webpageURL, title: info.title, author: info.uploader,
                start: partial ? start : nil, end: partial ? input.start + input.length : nil
            )
        )
        try Self.write(manifest, to: folder)
        return try install(folder, id: sceneID)
    }

    /// Imports a video file from disk (drag and drop).
    public func importFile(
        _ file: URL,
        options: ImportOptions,
        progress: @escaping @Sendable (ImportStage) -> Void
    ) async throws -> URL {
        let (_, ffmpeg, ffprobe) = try requireTools()
        let work = try makeWorkFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let probe = try await probeFile(file, ffprobe: ffprobe)
        let start = max(0, options.start ?? 0)
        let end = min(options.end ?? probe.duration, probe.duration)
        guard end > start else { throw ImportError.invalidRange }
        let input = EncodeInput(path: file.path, headers: [:], start: start, length: end - start,
                                width: probe.width, height: probe.height, fps: probe.fps)
        let name = file.deletingPathExtension().lastPathComponent
        // A downloaded video is named after where it came from: a wallpaper site's
        // scene after the wallpaper, Pixabay's after the video's number (the file name).
        let site = options.source.flatMap { $0.type == "file" ? nil : $0.type }
        let base = WallpaperSite.site(id: site) != nil ? (options.source?.title ?? name) : name
        let sceneID = Self.sceneID(prefix: site ?? "file", base: base, range: nil)
        let folder = work.appendingPathComponent(sceneID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await encode(input, options: options, ffmpeg: ffmpeg, into: folder, progress: progress)
        progress(.finishing)
        let manifest = SceneManifest(
            schema: 1, id: sceneID, title: options.title ?? name, kind: .video,
            entry: "video.mov", thumbnail: "thumb.jpg", tags: site == nil ? ["film"] : ["film", "tapeta"], fit: options.fit,
            source: options.source ?? SceneSource(type: "file", url: file.path, title: name)
        )
        try Self.write(manifest, to: folder)
        return try install(folder, id: sceneID)
    }

    /// Adds a scene played from the network: a live stream, or (`live: false`)
    /// a whole ordinary video in a loop, copied to the cache in the background
    /// when `cache` is on. Nothing is downloaded now; the scene stores the link.
    public func addStream(_ info: RemoteVideoInfo, fit: SceneFit, title: String? = nil,
                          live: Bool = true, cache: Bool = true) async throws -> URL {
        let work = try makeWorkFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let youtube = info.extractor == "youtube"
        let sceneID = Self.sceneID(prefix: live ? (youtube ? "yt-live" : "live") : (youtube ? "yt-full" : "full"),
                                   base: info.id, range: nil)
        let folder = work.appendingPathComponent(sceneID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var thumbnail: String?
        if let link = info.thumbnailURL, let url = URL(string: link),
           let (data, response) = try? await URLSession.shared.data(from: url),
           (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty {
            try data.write(to: folder.appendingPathComponent("thumb.jpg"))
            thumbnail = "thumb.jpg"
        } else if let file = try? await fetchThumbnail(info) {
            try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent("thumb.jpg"))
            thumbnail = "thumb.jpg"
        }
        let manifest = SceneManifest(
            schema: 1, id: sceneID, title: title ?? info.title, kind: .stream,
            url: live ? Self.streamPage(info) : info.webpageURL,
            stream: live ? nil : StreamOptions(live: false, cache: cache),
            thumbnail: thumbnail, tags: [live ? "na żywo" : "cały film", info.extractor], fit: fit,
            source: SceneSource(type: info.extractor, url: info.webpageURL, title: info.title, author: info.uploader)
        )
        try Self.write(manifest, to: folder)
        return try install(folder, id: sceneID)
    }

    // MARK: - Steps

    private func requireTools() throws -> (URL, URL, URL) {
        guard let ytDlp = tools.ytDlp, let ffmpeg = tools.ffmpeg, let ffprobe = tools.ffprobe else {
            throw ImportError.missingTools(tools.missing)
        }
        return (ytDlp, ffmpeg, ffprobe)
    }

    private func makeWorkFolder() throws -> URL {
        let work = Paths.cache.appendingPathComponent("Import", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return work
    }

    private func download(
        _ link: String, ytDlp: URL, ffmpeg: URL, into work: URL,
        progress: @escaping @Sendable (ImportStage) -> Void
    ) async throws -> URL {
        guard WebLink.isWeb(link) else { throw ImportError.badLink }
        let output = try await ProcessRunner.run(ytDlp, [
            "--no-playlist", "--no-warnings", "--newline", "--no-mtime",
            "-f", Self.formatSelector,
            "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path,
            "--progress-template",
            "download:SCENKA %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
            "-o", work.appendingPathComponent("source.%(ext)s").path,
            "--", link,
        ], captureStdout: false) { line, _ in
            guard line.hasPrefix("SCENKA ") else { return }
            let parts = line.split(separator: " ").dropFirst().map { Double($0) }
            guard let done = parts.first ?? nil else { return }
            let total = (parts.count > 1 ? parts[1] : nil) ?? (parts.count > 2 ? parts[2] : nil)
            if let total, total > 0 { progress(.downloading(min(1, done / total))) }
        }
        guard output.status == 0 else { throw ImportError.toolFailed("yt-dlp", output.stderrTail) }
        let files = (try? FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)) ?? []
        guard let file = files.first(where: { $0.lastPathComponent.hasPrefix("source.") && $0.pathExtension != "part" }) else {
            throw ImportError.toolFailed("yt-dlp", "Nie znaleziono pobranego pliku.")
        }
        return file
    }

    struct FileProbe {
        var duration: Double
        var width: Int?
        var height: Int?
        var fps: Double?
    }

    func probeFile(_ file: URL, ffprobe: URL) async throws -> FileProbe {
        let output = try await ProcessRunner.run(ffprobe, [
            "-v", "error", "-select_streams", "v:0",
            "-show_entries", "stream=width,height,r_frame_rate,avg_frame_rate,duration:format=duration",
            "-of", "json", file.path,
        ])
        guard output.status == 0, let data = output.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stream = (json["streams"] as? [[String: Any]])?.first else {
            throw ImportError.toolFailed("ffprobe", output.stderrTail)
        }
        let format = json["format"] as? [String: Any]
        let durations = [stream["duration"], format?["duration"]]
            .compactMap { ($0 as? String).flatMap(Double.init) }
            .filter { $0 > 0 }
        guard let duration = durations.min() else { throw ImportError.badMetadata }
        func rate(_ key: String) -> Double? {
            guard let text = stream[key] as? String else { return nil }
            let parts = text.split(separator: "/").compactMap { Double($0) }
            guard parts.count == 2, parts[1] > 0 else { return Double(text) }
            return parts[0] / parts[1]
        }
        let fps = [rate("avg_frame_rate"), rate("r_frame_rate")].compactMap { $0 }.first { $0 > 1 && $0 <= 1000 }
        return FileProbe(duration: duration, width: stream["width"] as? Int, height: stream["height"] as? Int, fps: fps)
    }

    struct EncodeInput {
        var path: String
        var headers: [String: String]
        var start: Double
        var length: Double
        var width: Int?
        var height: Int?
        var fps: Double?
    }

    /// Cuts, loops and encodes `input` into `folder/video.mov` plus `thumb.jpg`.
    private func encode(
        _ input: EncodeInput, options: ImportOptions, ffmpeg: URL, into folder: URL,
        progress: @escaping @Sendable (ImportStage) -> Void
    ) async throws {
        progress(.encoding(0))
        let fps = Self.outputFPS(source: input.fps, max: options.maxFPS)
        var crop: CropRect?
        if options.removeBars, let w = input.width, let h = input.height {
            crop = await detectBars(input, width: w, height: h, ffmpeg: ffmpeg)
        }
        let (width, height) = Self.outputSize(width: crop?.width ?? input.width ?? 1920,
                                              height: crop?.height ?? input.height ?? 1080)
        let length = input.length
        let fade = options.crossfade > 0 && length >= 4 ? min(options.crossfade, length / 4) : 0
        let outLength = length - fade
        let bitrate = Int(min(45e6, max(3e6, 0.06 * Double(width * height) * fps)))

        var graph = "[0:v]fps=\(Self.num(fps)),"
        if let crop { graph += "crop=\(crop.width):\(crop.height):\(crop.x):\(crop.y)," }
        graph += "scale=\(width):\(height):flags=lanczos,format=yuv420p,setsar=1"
        if fade > 0 {
            // The loop starts `fade` seconds in and ends by fading into the
            // first `fade` seconds, so its last frame leads into its first.
            graph += ",split=2[a][b];"
            graph += "[a]trim=start=\(Self.num(fade)):end=\(Self.num(length)),setpts=PTS-STARTPTS[main];"
            graph += "[b]trim=start=0:end=\(Self.num(fade)),setpts=PTS-STARTPTS[head];"
            graph += "[main][head]xfade=transition=fade:duration=\(Self.num(fade)):offset=\(Self.num(length - 2 * fade)),format=yuv420p[v]"
        } else {
            graph += ",trim=start=0:end=\(Self.num(length)),setpts=PTS-STARTPTS[v]"
        }

        var args = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", "-nostats"]
        if input.path.hasPrefix("http") {
            if !input.headers.isEmpty {
                args += ["-headers", input.headers.map { "\($0.key): \($0.value)\r\n" }.joined()]
            }
            args += ["-reconnect", "1", "-reconnect_streamed", "1", "-reconnect_delay_max", "5"]
        }
        if input.start > 0 { args += ["-ss", Self.num(input.start)] }
        args += ["-t", Self.num(length), "-i", input.path]
        let video = folder.appendingPathComponent("video.mov")
        args += [
            "-filter_complex", graph, "-map", "[v]",
            "-c:v", "hevc_videotoolbox", "-tag:v", "hvc1", "-b:v", String(bitrate),
            "-g", String(Int((fps * 2).rounded())), "-an", "-movflags", "+faststart",
            video.path,
        ]
        let output = try await ProcessRunner.run(ffmpeg, args, captureStdout: false) { line, isError in
            guard !isError, line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms=") else { return }
            if let micro = Double(line.split(separator: "=").last ?? ""), outLength > 0 {
                progress(.encoding(min(1, max(0, micro / 1e6 / outLength))))
            }
        }
        guard output.status == 0 else { throw ImportError.toolFailed("ffmpeg", output.stderrTail) }

        let thumb = try await ProcessRunner.run(ffmpeg, [
            "-hide_banner", "-nostdin", "-y", "-loglevel", "error",
            "-ss", Self.num(outLength * 0.3), "-i", video.path,
            "-frames:v", "1", "-vf", "scale=960:-2", "-q:v", "3",
            folder.appendingPathComponent("thumb.jpg").path,
        ])
        if thumb.status != 0 { importLog.error("Miniatura: \(thumb.stderrTail, privacy: .public)") }
    }

    struct CropRect: Equatable {
        var width: Int
        var height: Int
        var x: Int
        var y: Int
    }

    /// Finds black bars burnt into the picture (ffmpeg `cropdetect` over up to
    /// a minute of the clip). Only symmetric bars that take at least 2% of the
    /// frame count: a dark sky at the top is not a letterbox.
    private func detectBars(_ input: EncodeInput, width: Int, height: Int, ffmpeg: URL) async -> CropRect? {
        var args = ["-hide_banner", "-nostdin", "-nostats"]
        if input.path.hasPrefix("http"), !input.headers.isEmpty {
            args += ["-headers", input.headers.map { "\($0.key): \($0.value)\r\n" }.joined()]
        }
        if input.start > 0 { args += ["-ss", Self.num(input.start)] }
        args += ["-t", Self.num(min(input.length, 60)), "-i", input.path,
                 "-vf", "fps=2,cropdetect=limit=16:round=2:reset=0", "-an", "-f", "null", "-"]
        guard let output = try? await ProcessRunner.run(ffmpeg, args, captureStdout: false),
              output.status == 0,
              let line = output.stderrTail.split(separator: "\n").last(where: { $0.contains("crop=") }),
              let spec = line.split(separator: " ").last(where: { $0.hasPrefix("crop=") }) else { return nil }
        let numbers = spec.dropFirst(5).split(separator: ":").compactMap { Int($0) }
        guard numbers.count == 4 else { return nil }
        let rect = CropRect(width: numbers[0], height: numbers[1], x: numbers[2], y: numbers[3])
        return Self.acceptedCrop(rect, width: width, height: height)
    }

    static func acceptedCrop(_ rect: CropRect, width: Int, height: Int) -> CropRect? {
        guard rect.width > width / 4, rect.height > height / 4 else { return nil }
        let top = rect.y, bottom = height - rect.y - rect.height
        let left = rect.x, right = width - rect.x - rect.width
        let tolerance = 0.015
        let bars = Double(height - rect.height) >= 0.02 * Double(height) || Double(width - rect.width) >= 0.02 * Double(width)
        let symmetric = abs(Double(top - bottom)) <= tolerance * Double(height) && abs(Double(left - right)) <= tolerance * Double(width)
        guard bars, symmetric else { return nil }
        // Keep the picture whole if only one pair of bars is real.
        var result = rect
        if Double(width - rect.width) < 0.02 * Double(width) { result.x = 0; result.width = width }
        if Double(height - rect.height) < 0.02 * Double(height) { result.y = 0; result.height = height }
        return result
    }

    /// Moves a finished scene folder into the library, replacing an older
    /// import of the same video.
    private func install(_ folder: URL, id: String) throws -> URL {
        let target = Paths.userScenes.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: folder)
        } else {
            try fm.moveItem(at: folder, to: target)
        }
        return target
    }

    static func write(_ manifest: SceneManifest, to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(to: folder.appendingPathComponent("scene.json"), options: .atomic)
    }

    // MARK: - Helpers

    static func outputFPS(source: Double?, max: Double) -> Double {
        guard let source, source > 1 else { return 30 }
        if source <= max + 0.5 { return (source * 1000).rounded() / 1000 }
        // 240 → 60, 120 → 60, 100 → 50: keep an integer ratio where possible.
        var divisor = 2.0
        while source / divisor > max + 0.5 { divisor += 1 }
        return (source / divisor * 1000).rounded() / 1000
    }

    /// Caps the long side at 3840 px (4K) and keeps both sides even.
    static func outputSize(width: Int, height: Int) -> (Int, Int) {
        let longSide = Double(Swift.max(width, height))
        let scale = Swift.min(1, 3840 / longSide)
        func even(_ value: Double) -> Int { Swift.max(2, Int((value / 2).rounded()) * 2) }
        return (even(Double(width) * scale), even(Double(height) * scale))
    }

    static func sceneID(prefix: String, base: String, range: (Double, Double)?) -> String {
        func clean(_ text: String) -> String {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
            let mapped = text.folding(options: .diacriticInsensitive, locale: .current)
                .unicodeScalars.map { allowed.contains($0) && $0.isASCII ? Character($0) : "-" }
            return String(mapped).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        }
        var id = "\(clean(prefix))-\(clean(base))"
        if let range { id += "-\(Int(range.0))-\(Int(range.1.rounded()))" }
        return String(id.prefix(80))
    }

    static func num(_ value: Double) -> String {
        String(format: "%.3f", value)
    }
}

/// Times as the user types them: `83`, `1:23`, `1:02:03`, `1:23.5`.
public enum TimeCode {
    public static func parse(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part.replacingOccurrences(of: ",", with: ".")), value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }

    public static func format(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
