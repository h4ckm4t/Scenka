import Foundation

/// Turns a stream page (YouTube Live, Twitch…) into an HLS address AVPlayer
/// can play. A direct `.m3u8` address is used as it is.
public enum StreamResolver {
    static let formatSelector = "b[height<=2160][protocol^=m3u8]/b[height<=2160]/b"

    public static func resolve(_ page: String, tools: ExternalTools = .locate()) async throws -> URL {
        if page.lowercased().contains(".m3u8"), let url = URL(string: page) { return url }
        guard let ytDlp = tools.ytDlp else { throw ImportError.missingTools(["yt-dlp"]) }
        let output = try await ProcessRunner.run(ytDlp, [
            "-J", "--no-playlist", "--no-warnings", "-f", formatSelector, page,
        ])
        guard output.status == 0, let data = output.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ImportError.toolFailed("yt-dlp", output.stderrTail)
        }
        // The master playlist lets AVPlayer pick the quality itself.
        for key in ["manifest_url", "url"] {
            if let text = json[key] as? String, let url = URL(string: text) { return url }
        }
        if let requested = json["requested_formats"] as? [[String: Any]],
           let text = requested.first?["manifest_url"] as? String ?? requested.first?["url"] as? String,
           let url = URL(string: text) {
            return url
        }
        throw ImportError.badMetadata
    }
}
