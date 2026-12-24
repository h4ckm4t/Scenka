import Darwin
import Foundation
import ScenkaCore

/// Brings the lock screen back after Scenka was updated.
///
/// Replacing the app can end the running wallpaper extension. WallpaperAgent
/// (the system process that shows it) then keeps its old surface, which answers
/// every call with an error, until the next login. A restarted agent creates new
/// surfaces with the new extension; macOS starts it again by itself.
enum ExtensionUpdate {
    private static let extensionID = "local.scenka.app.wallpaper"
    private static let agentPath = "/System/Library/CoreServices/WallpaperAgent.app/Contents/MacOS/WallpaperAgent"

    /// Call at launch. Does nothing unless the agent is older than the extension on
    /// disk, so it happens at most once per update and never at a normal login.
    static func refreshAgentIfNeeded() {
        // A copy just dragged in from the DMG is registered with the system during launch.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
            guard let installed = installDate(), let agent = runningAgent(), agent.started < installed else { return }
            guard isChosen() else {
                Log.app.info("Nowa wersja rozszerzenia, ale tapeta systemowa nie jest ze Scenki")
                return
            }
            let result = kill(agent.pid, SIGTERM)
            Log.app.info("Nowa wersja rozszerzenia: odświeżam WallpaperAgent (pid \(agent.pid, privacy: .public), wynik \(result, privacy: .public))")
        }
    }

    /// When the extension's executable was put in place. The change time, because
    /// copying keeps the modification date from the build.
    private static func installDate() -> Date? {
        let path = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Extensions/ScenkaWallpaper.appex/Contents/MacOS/ScenkaWallpaper").path
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9)
    }

    /// The user's own agent, found by its full path.
    private static func runningAgent() -> (pid: pid_t, started: Date)? {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&query, 4, nil, &size, nil, 0) == 0 else { return nil }
        // Room for processes that start between the two calls.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&query, 4, &list, &size, nil, 0) == 0 else { return nil }
        for process in list.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            let pid = process.kp_proc.p_pid
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0,
                  String(cString: buffer) == agentPath else { continue }
            let start = process.kp_proc.p_un.__p_starttime
            return (pid, Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1e6))
        }
        return nil
    }

    /// Whether a Scenka wallpaper is the system's choice; otherwise there is nothing to repair.
    private static func isChosen() -> Bool {
        let index = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        guard let data = try? Data(contentsOf: index),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return false }
        return contains(plist)
    }

    private static func contains(_ value: Any) -> Bool {
        if let text = value as? String { return text == extensionID }
        if let list = value as? [Any] { return list.contains(where: contains) }
        if let dictionary = value as? [String: Any] { return dictionary.values.contains(where: contains) }
        return false
    }
}
