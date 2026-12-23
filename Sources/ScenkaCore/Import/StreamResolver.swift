import Foundation

/// Turns a stream page (YouTube Live, Twitch…) or a video page into an address
/// AVPlayer can play. A direct `.m3u8` address is used as it is.
public enum StreamResolver {
    static let liveSelector = "b[height<=2160][protocol^=m3u8]/b[height<=2160]/b"
    /// Ordinary videos: the HLS playlist (H.264 up to 1080p; AVPlayer picks the
    /// quality as the connection allows), else one MP4 file.
    static let videoSelector = "bv*[protocol^=m3u8][height<=2160]/b[protocol^=m3u8]/bv*[ext=mp4][vcodec^=avc1][height<=1080]/b[ext=mp4]/b"

    public static func resolve(_ page: String, live: Bool = true, tools: ExternalTools = .locate()) async throws -> URL {
        // The page comes from scene.json: a web address only, passed after `--`.
        guard WebLink.isWeb(page) else { throw ImportError.badLink }
        if page.lowercased().contains(".m3u8"), let url = URL(string: page) { return url }
        guard let ytDlp = tools.ytDlp else { throw ImportError.missingTools(["yt-dlp"]) }
        let output = try await ProcessRunner.run(ytDlp, [
            "-J", "--no-playlist", "--no-warnings", "-f", live ? liveSelector : videoSelector, "--", page,
        ])
        guard output.status == 0, let data = output.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ImportError.toolFailed("yt-dlp", output.stderrTail)
        }
        // The master playlist lets AVPlayer pick the quality itself.
        for key in ["manifest_url", "url"] {
            if let url = WebLink.web(json[key] as? String) { return url }
        }
        if let requested = json["requested_formats"] as? [[String: Any]],
           let url = WebLink.web(requested.first?["manifest_url"] as? String ?? requested.first?["url"] as? String) {
            return url
        }
        throw ImportError.badMetadata
    }
}
