import Foundation

/// The command-line tools the importer uses (yt-dlp, ffmpeg, ffprobe).
///
/// An app started from Finder gets only the system PATH, so the tools are
/// looked up in Homebrew's and the other usual folders as well, and child
/// processes get the same folders on their PATH: yt-dlp needs deno (or node)
/// for YouTube and ffmpeg for cutting.
public struct ExternalTools: Sendable {
    public let ytDlp: URL?
    public let ffmpeg: URL?
    public let ffprobe: URL?

    public static func locate() -> ExternalTools {
        ExternalTools(ytDlp: find("yt-dlp"), ffmpeg: find("ffmpeg"), ffprobe: find("ffprobe"))
    }

    /// Names of the missing tools, for the error message.
    public var missing: [String] {
        var names: [String] = []
        if ytDlp == nil { names.append("yt-dlp") }
        if ffmpeg == nil { names.append("ffmpeg") }
        if ffprobe == nil { names.append("ffprobe") }
        return names
    }

    static var searchFolders: [String] {
        let home = NSHomeDirectory()
        var folders = [
            "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin",
            home + "/.local/bin", home + "/.deno/bin", home + "/bin",
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            folders += path.split(separator: ":").map(String.init)
        }
        folders += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        return folders.filter { seen.insert($0).inserted }
    }

    static func find(_ name: String) -> URL? {
        for folder in searchFolders {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    /// Environment for child processes.
    static var childEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchFolders.joined(separator: ":")
        // Python (yt-dlp) prints UTF-8 titles and progress without buffering.
        env["PYTHONIOENCODING"] = "utf-8"
        env["PYTHONUNBUFFERED"] = "1"
        env["LC_ALL"] = env["LC_ALL"] ?? "en_US.UTF-8"
        return env
    }
}
