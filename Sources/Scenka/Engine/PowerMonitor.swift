import AppKit
import IOKit.ps
import ScenkaCore

/// Watches whatever can make the wallpaper invisible or costly: screen lock,
/// display sleep, screen saver, user switching, Low Power Mode, temperature, battery.
final class PowerMonitor {
    private(set) var screenLocked = false
    private(set) var displaysAsleep = false
    private(set) var systemSleeping = false
    private(set) var screenSaverRunning = false
    private(set) var sessionInactive = false
    private(set) var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    private(set) var thermalState = ProcessInfo.processInfo.thermalState
    private(set) var onBattery = false

    var onChange: (() -> Void)?

    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var powerSource: CFRunLoopSource?

    func start() {
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           let locked = session["CGSSessionScreenIsLocked"] as? Bool {
            screenLocked = locked
        }
        updateBattery()

        let distributed = DistributedNotificationCenter.default()
        observe(distributed, "com.apple.screenIsLocked") { $0.screenLocked = true }
        observe(distributed, "com.apple.screenIsUnlocked") { $0.screenLocked = false }
        observe(distributed, "com.apple.screensaver.didstart") { $0.screenSaverRunning = true }
        observe(distributed, "com.apple.screensaver.didstop") { $0.screenSaverRunning = false }

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.screensDidSleepNotification.rawValue) { $0.displaysAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification.rawValue) { $0.displaysAsleep = false }
        observe(workspace, NSWorkspace.willSleepNotification.rawValue) { $0.systemSleeping = true }
        observe(workspace, NSWorkspace.didWakeNotification.rawValue) { $0.systemSleeping = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification.rawValue) { $0.sessionInactive = true }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification.rawValue) { $0.sessionInactive = false }

        let local = NotificationCenter.default
        observe(local, Notification.Name.NSProcessInfoPowerStateDidChange.rawValue) {
            $0.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        observe(local, ProcessInfo.thermalStateDidChangeNotification.rawValue) {
            $0.thermalState = ProcessInfo.processInfo.thermalState
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.updateBattery()
            monitor.changed()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .defaultMode) }
        powerSource = nil
    }

    /// Why the wallpaper should pause now, or `nil` when it can play.
    func pauseReason(_ energy: EnergySettings) -> String? {
        if screenLocked && !energy.playWhenLocked { return "ekran zablokowany" }
        if displaysAsleep { return "ekran uśpiony" }
        if systemSleeping { return "Mac uśpiony" }
        if screenSaverRunning { return "działa wygaszacz" }
        if sessionInactive { return "zalogowany inny użytkownik" }
        if energy.pauseOnLowPower && lowPowerMode { return "tryb niskiego zużycia energii" }
        if energy.pauseOnThermalPressure && (thermalState == .serious || thermalState == .critical) { return "wysoka temperatura" }
        if energy.pauseOnBattery && onBattery { return "zasilanie z baterii" }
        return nil
    }

    private func updateBattery() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return }
        onBattery = (type == kIOPSBatteryPowerValue)
    }

    private func observe(_ center: NotificationCenter, _ name: String, _ update: @escaping (PowerMonitor) -> Void) {
        let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            update(self)
            Log.power.info("\(name, privacy: .public)")
            self.changed()
        }
        tokens.append((center, token))
    }

    private func changed() {
        if Thread.isMainThread {
            onChange?()
        } else {
            DispatchQueue.main.async { [weak self] in self?.onChange?() }
        }
    }
}
