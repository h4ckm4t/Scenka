import AppKit
import ScenkaCore

/// One Scenka at a time, also when there are several copies of the app (from
/// the DMG, `~/Applications`, `build/`) or it is started with `open -n`.
///
/// The running app holds a lock on a file; the system releases it when the
/// process ends, even after a crash. A second copy asks the first one to show
/// itself and quits. `Scenka --import` works next to the running app.
enum SingleInstance {
    private static let showRequest = Notification.Name("local.scenka.app.show")
    /// Kept open for the life of the process: closing it would drop the lock.
    nonisolated(unsafe) private static var descriptor: Int32 = -1

    /// Call before the app starts; does not return when Scenka already runs.
    static func claimOrExit() {
        // An app being replaced (update, rebuild) may need a moment to quit.
        let deadline = Date().addingTimeInterval(2)
        while !claim() {
            if Date() > deadline {
                Log.app.info("Scenka już działa: zamykam drugą kopię")
                DistributedNotificationCenter.default().postNotificationName(
                    showRequest, object: nil, userInfo: nil, deliverImmediately: true)
                exit(0)
            }
            usleep(100_000)
        }
    }

    private static func claim() -> Bool {
        if descriptor < 0 {
            try? FileManager.default.createDirectory(at: Paths.appSupport, withIntermediateDirectories: true)
            // O_CLOEXEC: yt-dlp and ffmpeg must not inherit the lock and outlive the app with it.
            descriptor = open(Paths.appSupport.appendingPathComponent(".scenka.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        }
        // Without a lock file (a full or read-only disk) the app still starts.
        guard descriptor >= 0 else { return true }
        return flock(descriptor, LOCK_EX | LOCK_NB) == 0 || errno != EWOULDBLOCK
    }

    /// The running app: shows the library when another copy was started.
    static func listen(_ show: @escaping @MainActor () -> Void) {
        DistributedNotificationCenter.default().addObserver(forName: showRequest, object: nil, queue: .main) { _ in
            Log.app.info("Uruchomiono drugą kopię: pokazuję bibliotekę")
            MainActor.assumeIsolated { show() }
        }
    }
}
