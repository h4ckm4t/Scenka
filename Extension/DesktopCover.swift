import Foundation

/// Whether the Scenka app draws its own scene over the desktop right now.
///
/// The app publishes its process id as the state of a Darwin notification
/// while its desktop windows are up, and 0 otherwise. While they are up, the
/// extension holds its desktop surfaces still (the lock screen and the screen
/// saver keep playing), so the same screen is not decoded twice. If the app
/// dies without saying so, a liveness check lets the desktop play again.
final class DesktopCover: @unchecked Sendable {
    static let shared = DesktopCover()
    static let notification = "local.scenka.desktop-window"

    private var token: Int32 = 0
    private let lock = NSLock()
    private var appPID: pid_t = 0
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "local.scenka.wallpaper.cover", qos: .utility)

    var isCovered: Bool {
        lock.lock(); defer { lock.unlock() }
        return appPID != 0
    }

    func start() {
        let status = notify_register_dispatch(Self.notification, &token, queue) { [weak self] token in
            self?.read(token)
        }
        guard status == UInt32(NOTIFY_STATUS_OK) else {
            extLog("Okno Scenki: rejestracja powiadomienia nie powiodła się (\(status))")
            return
        }
        queue.async { [self] in read(token) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.checkAlive() }
        timer.resume()
        self.timer = timer
    }

    private func read(_ token: Int32) {
        var state: UInt64 = 0
        notify_get_state(token, &state)
        var pid = pid_t(truncatingIfNeeded: state)
        if pid != 0 && !Self.isAlive(pid) { pid = 0 }
        set(pid)
    }

    private func checkAlive() {
        lock.lock()
        let pid = appPID
        lock.unlock()
        if pid != 0 && !Self.isAlive(pid) { set(0) }
    }

    private func set(_ pid: pid_t) {
        lock.lock()
        let changed = (appPID != 0) != (pid != 0)
        appPID = pid
        lock.unlock()
        guard changed else { return }
        extLog("Okno Scenki na pulpicie: \(pid != 0 ? "tak (pid \(pid))" : "nie")")
        Surfaces.applyPlaybackToAll()
    }

    /// The sandbox may refuse the signal check, but EPERM still means the process exists.
    private static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
