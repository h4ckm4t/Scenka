import AppKit
import ScenkaCore

/// Test aids behind `scenka://debug?do=…`, for the README's screenshots. Off
/// unless switched on:
///
///     defaults write local.scenka.app debugCommands -bool true
///     open -g "scenka://debug?do=shot&name=desktop"              # Scenka's windows, composited
///     open -g "scenka://debug?do=shot&name=library&window=library" # one window with its shadow
///     open -g "scenka://debug?do=menu&name=menu"                 # opens the menu, shoots, closes it
///     open -g "scenka://debug?do=frame&window=library&x=80&y=120&w=1140&h=760"
///     open -g "scenka://debug?do=import-file&path=/path/to/film.mov"
///     open -g "scenka://debug?do=import-start"                   # "Dodaj" in the import window
///     defaults delete local.scenka.app debugCommands
///
/// Pictures go to Cache/Snapshots and hold only Scenka's own windows, so other
/// apps, the desktop icons and the menu bar stay out. Since macOS 15 even an
/// app's own windows need the screen recording permission (`do=allow` asks).
@MainActor
enum DebugCommands {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "debugCommands") }

    static func handle(_ query: [String: String]) {
        guard enabled else {
            Log.app.error("scenka://debug jest wyłączone (defaults debugCommands)")
            return
        }
        // The name becomes a file name in Cache/Snapshots: letters, digits, - and _ only.
        let cleaned = String((query["name"] ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.prefix(60))
        let name = cleaned.isEmpty ? "shot" : cleaned
        switch query["do"] {
        case "shot":
            if let id = query["window"] {
                if let window = window(id) { shoot(window: window, name: name) }
            } else {
                shootAll(name: name)
            }
        case "menu":
            let delay = query["delay"].flatMap(Double.init) ?? 0.8
            StatusMenuController.current?.openForTest(after: delay) { shootAll(name: name) }
        case "frame":
            guard let window = query["window"].flatMap(window(_:)), let screen = window.screen ?? NSScreen.main,
                  let x = query["x"].flatMap(Double.init), let y = query["y"].flatMap(Double.init) else { return }
            let width = query["w"].flatMap(Double.init) ?? window.frame.width
            let height = query["h"].flatMap(Double.init) ?? window.frame.height
            window.setFrame(NSRect(x: screen.frame.minX + x, y: screen.frame.maxY - y - height, width: width, height: height), display: true)
        case "close":
            query["window"].flatMap(window(_:))?.close()
        case "record-all":
            SceneBaker.shared.recordAll()
        case "allow":
            if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        case "import-file":
            guard let path = query["path"] else { return }
            ImportWindowController.shared.show(file: URL(fileURLWithPath: path))
        case "import-start":
            ImportWindowController.shared.testStart()
        default:
            Log.app.error("Nieznane polecenie debug: \(query["do"] ?? "", privacy: .public)")
        }
    }

    private static func window(_ id: String) -> NSWindow? {
        switch id {
        case "library": return NSApp.windows.first { $0.title == "Biblioteka Scenki" && $0.isVisible }
        case "import": return NSApp.windows.first { $0.title.hasPrefix("Dodaj") && !$0.title.contains("Shadertoy") && $0.isVisible }
        case "settings": return NSApp.windows.first { $0.title == "Ustawienia Scenki" && $0.isVisible }
        case "shadertoy": return NSApp.windows.first { $0.title == "Dodaj shader ze Shadertoy" && $0.isVisible }
        case "sites": return NSApp.windows.first { $0.title == "Tapety ze stron" && $0.isVisible }
        case "pixabay": return NSApp.windows.first { $0.title == "Filmy z Pixabay" && $0.isVisible }
        case "desktop": return NSApp.windows.first { $0 is DesktopWindow }
        default: return nil
        }
    }

    // MARK: Pictures

    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private typealias CreateImageFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?

    /// The window server calls are gone from the SDK (macOS 15 points to
    /// ScreenCaptureKit) but still answer at run time; looked up by name.
    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle = dlopen(nil, RTLD_NOW), let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    /// Every on-screen window of this process, front to back.
    private static func ownWindowIDs() -> [CGWindowID] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let pid = Int(getpid())
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? Int) == pid else { return nil }
            return (info[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) }
        }
    }

    private static func shootAll(name: String) {
        guard let create = symbol("CGWindowListCreateImageFromArray", as: CreateImageFromArray.self) else {
            Log.app.error("Brak CGWindowListCreateImageFromArray")
            return
        }
        let ids = ownWindowIDs()
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let array = ids.map { NSNumber(value: $0) } as CFArray
        guard let image = create(bounds, array, CGWindowImageOption.bestResolution.rawValue)?.takeRetainedValue() else {
            Log.app.error("Zrzut okien się nie udał")
            return
        }
        write(image, name: name)
        Log.app.info("Zrzut \(ids.count) okien: \(name, privacy: .public) \(image.width)×\(image.height)")
    }

    private static func shoot(window: NSWindow, name: String) {
        guard let create = symbol("CGWindowListCreateImage", as: CreateImage.self),
              let image = create(.null, CGWindowListOption.optionIncludingWindow.rawValue, CGWindowID(window.windowNumber),
                                 CGWindowImageOption.bestResolution.rawValue)?.takeRetainedValue() else {
            Log.app.error("Zrzut okna się nie udał")
            return
        }
        write(image, name: name)
        Log.app.info("Zrzut okna: \(name, privacy: .public) \(image.width)×\(image.height)")
    }

    private static func write(_ image: CGImage, name: String) {
        let url = Paths.snapshots.appendingPathComponent("\(name).png")
        try? FileManager.default.createDirectory(at: Paths.snapshots, withIntermediateDirectories: true)
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
}
