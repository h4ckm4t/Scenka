import AppKit

/// Where the mouse cursor is, and whether it is over the bare desktop, for
/// animations that react to it. Only the cursor position is read (no clicks,
/// no keys), so it needs no permission.
///
/// "Over the desktop" means the frontmost window at the cursor sits below
/// normal windows: Finder's desktop (icons) or Scenka's own wallpaper. Over an
/// app window, the Dock or the menu bar the cursor does not count.
final class CursorTracker {
    static let shared = CursorTracker()

    /// Settings › Animacje reagują na kursor.
    var enabled = true

    struct Sample {
        /// Screen coordinates (origin bottom left of the main screen).
        let location: NSPoint
        /// Over the desktop and moved in the last few seconds.
        let active: Bool
    }

    /// After this long without moving, the cursor stops counting.
    static let idleTimeout: CFTimeInterval = 4

    private var last: Sample?
    private var lastSampleTime: CFTimeInterval = 0
    private var lastLocation = NSPoint(x: -1, y: -1)
    private var lastMove: CFTimeInterval = 0
    private var overDesktop = false
    private var lastHitTest: CFTimeInterval = 0
    private var layerOfWindow: [Int: Int] = [:]
    private var layerCacheTime: CFTimeInterval = 0

    /// The current state; several displays asking in the same frame share one reading.
    func sample() -> Sample? {
        guard enabled else { return nil }
        let now = CACurrentMediaTime()
        if let last, now - lastSampleTime < 0.004 { return last }
        lastSampleTime = now

        let location = NSEvent.mouseLocation
        let moved = location != lastLocation
        if moved {
            lastLocation = location
            lastMove = now
        }
        // Asking the window server who is under the cursor: when it moved (at most
        // 20 times a second) and now and then while it rests (windows move too).
        if (moved && now - lastHitTest > 0.05) || now - lastHitTest > 0.5 {
            lastHitTest = now
            overDesktop = isDesktop(at: location, now: now)
        }
        let sample = Sample(location: location, active: overDesktop && now - lastMove < Self.idleTimeout)
        last = sample
        return sample
    }

    private func isDesktop(at location: NSPoint, now: CFTimeInterval) -> Bool {
        let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        guard number > 0 else { return true }
        if NSApp.windows.contains(where: { $0.windowNumber == number && $0 is DesktopWindow }) { return true }
        if now - layerCacheTime > 5 {
            layerOfWindow.removeAll()
            layerCacheTime = now
        }
        let layer: Int
        if let cached = layerOfWindow[number] {
            layer = cached
        } else {
            let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]]
            layer = (info?.first?[kCGWindowLayer as String] as? Int) ?? 0
            layerOfWindow[number] = layer
        }
        return layer < Int(CGWindowLevelForKey(.normalWindow))
    }
}
