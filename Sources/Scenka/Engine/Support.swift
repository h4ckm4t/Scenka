import AppKit
import os

enum Log {
    static let app = Logger(subsystem: "local.scenka.app", category: "app")
    static let engine = Logger(subsystem: "local.scenka.app", category: "engine")
    static let render = Logger(subsystem: "local.scenka.app", category: "render")
    static let power = Logger(subsystem: "local.scenka.app", category: "power")
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// Stable display identifier (survives reboots and reconnecting).
    var displayUUID: String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
           let text = CFUUIDCreateString(nil, uuid) as String? {
            return text
        }
        return "display-\(displayID)"
    }
}

enum PNGWriter {
    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
