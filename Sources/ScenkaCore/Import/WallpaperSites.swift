import Foundation

/// Sites with free animated wallpapers that Scenka opens in its own browser
/// window. The user picks a wallpaper and clicks the site's own download
/// button; the downloaded video goes through the normal import (crop, loop).
/// Nothing is scraped: Scenka sees only what the user downloads.
public struct WallpaperSite: Sendable, Hashable, Identifiable {
    /// Also the scene's `source.type`.
    public let id: String
    public let name: String
    public let home: URL
    /// The site and its subdomains (go.moewalls.com serves MoeWalls' files).
    public let domain: String

    public static let moewalls = WallpaperSite(
        id: "moewalls", name: "MoeWalls", home: URL(string: "https://moewalls.com/")!, domain: "moewalls.com")
    public static let motionbgs = WallpaperSite(
        id: "motionbgs", name: "MotionBGs", home: URL(string: "https://motionbgs.com/")!, domain: "motionbgs.com")
    public static let all = [moewalls, motionbgs]

    /// Most wallpapers there are fan art of games and anime, with no stated licence.
    public static let license = "nieznana (strona z tapetami), tylko do użytku prywatnego"

    /// Video files the import takes; anything else the site sends is refused.
    public static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "webm", "mkv"]
    /// Wallpapers are 10–300 MB; a bigger "video" is not one.
    public static let maxDownloadBytes: Int64 = 3 << 30

    /// Whether `url` is a page of this site (https only).
    public func owns(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == domain || host.hasSuffix("." + domain)
    }

    public static func site(for url: URL) -> WallpaperSite? {
        all.first { $0.owns(url) }
    }

    public static func site(id: String?) -> WallpaperSite? {
        all.first { $0.id == id }
    }

    /// A link the user typed or pasted, if it leads to one of the sites.
    public static func link(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), site(for: url) != nil else { return nil }
        return url
    }

    /// "Rainy Night Coffee By The Window Live Wallpaper - MoeWalls" → "Rainy Night Coffee By The Window".
    public static func cleanTitle(_ title: String?) -> String? {
        guard var text = title?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        for separator in [" - ", " – ", " | "] {
            if let range = text.range(of: separator, options: .backwards),
               all.contains(where: { text[range.upperBound...].localizedCaseInsensitiveContains($0.name) }) {
                text = String(text[..<range.lowerBound])
            }
        }
        for suffix in [" Live Wallpaper", " Wallpaper"] where text.lowercased().hasSuffix(suffix.lowercased()) {
            text = String(text.dropLast(suffix.count))
            break
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(120))
    }

    /// The file name a download is saved under: the server's suggestion made safe
    /// (no folders, no hidden files), or `nil` when it is not a video.
    public static func fileName(suggested: String, mimeType: String?) -> String? {
        var name = (suggested as NSString).lastPathComponent
            .filter { !$0.isNewline && $0 != "/" && $0 != ":" && $0 != "\\" }
        while name.hasPrefix(".") { name.removeFirst() }
        name = String(name.prefix(120))
        let ext = (name as NSString).pathExtension.lowercased()
        if videoExtensions.contains(ext) { return name }
        guard mimeType?.lowercased().hasPrefix("video/") == true else { return nil }
        let base = (name as NSString).deletingPathExtension
        return (base.isEmpty ? "tapeta" : base) + ".mp4"
    }

    /// A new, empty folder for one download in Cache/Downloads.
    public static func downloadFolder() throws -> URL {
        let folder = Paths.downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Downloads that never made it into a scene (the import window was closed).
    public static func cleanDownloads(olderThan age: TimeInterval = 24 * 3600) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: Paths.downloads, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for folder in folders {
            let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(date) > age { try? fm.removeItem(at: folder) }
        }
    }
}
