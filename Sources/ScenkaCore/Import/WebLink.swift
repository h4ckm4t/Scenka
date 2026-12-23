import Foundation

/// Addresses handed to yt-dlp, ffmpeg, AVPlayer and URLSession come from scene
/// files, web pages (`scenka://import`) and video metadata, so they are checked
/// first: http or https with a host, no spaces. yt-dlp also gets them after
/// `--`, so a value starting with `-` can never be read as one of its options
/// (such as `--exec`).
public enum WebLink {
    public static func isWeb(_ text: String) -> Bool {
        guard text.count < 8192, !text.contains(where: { $0.isWhitespace }),
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// The address, if it passes `isWeb`.
    public static func web(_ text: String?) -> URL? {
        guard let text, isWeb(text) else { return nil }
        return URL(string: text)
    }
}
