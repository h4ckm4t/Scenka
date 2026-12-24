import AppKit
import AVFoundation
import QuartzCore

/// What WallpaperAgent asks of the extension. Each wallpaper surface (desktop
/// of one display, lock screen, screen saver, preview in System Settings) is
/// acquired, updated (presentation mode, activity), snapshotted and finally
/// invalidated. Request objects are private Swift types read with `Mirror`,
/// as in Phosphene and Aerial.
final class XPCHandler: NSObject, WallpaperExtensionXPCProtocol {
    private let lock = NSLock()
    private var proxy: (any WallpaperExtensionProxyXPCProtocol)?
    var agentProxy: (any WallpaperExtensionProxyXPCProtocol)? {
        get { lock.lock(); defer { lock.unlock() }; return proxy }
        set { lock.lock(); defer { lock.unlock() }; proxy = newValue }
    }

    // MARK: - Surfaces

    func acquire(withId id: Any?, request: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        let destination = RequestParser.destination(request)
        let choice = RequestParser.choice(request)
        let uuid = RequestParser.wallpaperUUID(id) ?? Self.fallbackUUID(display: destination.displayID ?? 0)
        let mode = RequestParser.presentationMode(request)
        extLog("acquire \(uuid.uuidString.prefix(8)) wybór=\(choice ?? "-") \(Int(destination.size.width))×\(Int(destination.size.height))@\(destination.scale)x monitor=\(destination.displayID ?? 0) podgląd=\(destination.isPreview) tryb=\(mode ?? "-")")
        nonisolated(unsafe) let unsafeReply = reply
        Surfaces.queue.async {
            let item = WallpaperLibrary.shared.item(choice)
            if let surface = Surfaces.byID[uuid] {
                surface.cancelTeardown()
                surface.resize(destination.size, scale: destination.scale)
                if let mode { surface.mode = mode }
                if surface.itemID != item?.id { surface.show(item) }
                surface.applyPlayback()
                unsafeReply(createRemoteContextXPC(contextId: surface.context.contextId), nil)
                return
            }
            guard let surface = Surface(size: destination.size, scale: destination.scale,
                                        displayID: destination.displayID, isPreview: destination.isPreview) else {
                extLog("acquire: nie da się utworzyć CAContext")
                unsafeReply(nil, NSError(domain: "ScenkaWallpaper", code: 1, userInfo: [NSLocalizedDescriptionKey: "CAContext"]))
                return
            }
            if let mode { surface.mode = mode }
            Surfaces.byID[uuid] = surface
            surface.show(item)
            surface.applyPlayback()
            unsafeReply(createRemoteContextXPC(contextId: surface.context.contextId), nil)
        }
    }

    func update(withId id: Any?, request: Any?, reply: @escaping ((any Error)?) -> Void) {
        let uuid = RequestParser.wallpaperUUID(id)
        let mode = RequestParser.presentationMode(request)
        let activity = RequestParser.activityState(request)
        let destination = RequestParser.destinationIfPresent(request)
        extLog("update \(uuid.map { String($0.uuidString.prefix(8)) } ?? "wszystkie") tryb=\(mode ?? "-") aktywność=\(activity ?? "-")")
        Surfaces.queue.async {
            let targets = uuid.flatMap { Surfaces.byID[$0] }.map { [$0] } ?? Array(Surfaces.byID.values)
            for surface in targets {
                if let mode { surface.mode = mode }
                if let activity { surface.suspended = activity.contains("suspended") }
                if let destination { surface.resize(destination.size, scale: destination.scale) }
                surface.applyPlayback()
            }
        }
        reply(nil)
    }

    func invalidate(withId id: Any?, reply: @escaping ((any Error)?) -> Void) {
        let uuid = RequestParser.wallpaperUUID(id)
        extLog("invalidate \(uuid.map { String($0.uuidString.prefix(8)) } ?? "-")")
        Surfaces.queue.async {
            guard let uuid, let surface = Surfaces.byID[uuid] else { return }
            // The agent often acquires the same surface again right away
            // (lock → unlock); keep it for a while.
            surface.scheduleTeardown(after: 10) {
                Surfaces.byID[uuid] = nil
            }
        }
        reply(nil)
    }

    func snapshot(withId id: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        let uuid = RequestParser.wallpaperUUID(id)
        nonisolated(unsafe) let unsafeReply = reply
        Surfaces.queue.async {
            let surface = uuid.flatMap { Surfaces.byID[$0] } ?? Surfaces.byID.values.first
            guard let surface else {
                unsafeReply(nil, nil)
                return
            }
            let item = surface.item
            surface.snapshot { payload in
                unsafeReply(payload, nil)
                if payload != nil { SnapshotRefresh.delivered(item) }
            }
        }
    }

    // MARK: - System Settings

    func provideSettingsViewModels(withContentTypes types: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        WallpaperLibrary.shared.reload()
        let models = SettingsModels.build()
        extLog("Ustawienia: \(WallpaperLibrary.shared.items.count) tapet\(models == nil ? " (błąd modelu)" : "")")
        reply(models ?? SettingsModels.empty(), nil)
    }

    func addChoiceRequest(withChoiceRequest request: Any?, onBehalfOfProcess process: Any?, reply: @escaping (Any?, (any Error)?) -> Void) {
        reply(nil, nil)
    }

    func removeChoiceRequest(withChoiceRequest request: Any?, reply: @escaping ((any Error)?) -> Void) {
        reply(nil)
    }

    func selectedChoicesDidChange(for id: Any?, reply: @escaping ((any Error)?) -> Void) {
        agentProxy?.invalidateSnapshots { _ in }
        reply(nil)
    }

    func invokeContextMenuAction(withMenuItemID menuItemID: Any?, groupItemID: Any?, reply: @escaping ((any Error)?) -> Void) {
        reply(nil)
    }

    func isChoiceDownloaded(with choiceID: Any?, reply: @escaping (NSNumber?, (any Error)?) -> Void) {
        reply(NSNumber(value: true), nil)
    }

    func download(withChoiceID choiceID: Any?, reply: @escaping ((any Error)?) -> Void) -> Any? {
        reply(nil)
        return nil
    }

    func pauseDownload(for choiceID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func cancelDownload(for choiceID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func resumeDownload(for choiceID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func removeDownload(for choiceID: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func migrateSelectedChoice(for id: Any?, reply: @escaping (Any?, (any Error)?) -> Void) { reply(nil, nil) }
    func migrate(from: Any?, to: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func skipShuffledContent(withId id: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }
    func canSkipShuffledContent(withId id: Any?, reply: @escaping (Bool, (any Error)?) -> Void) { reply(false, nil) }
    func handleDebugRequest(for request: Any?, reply: @escaping (Any?, (any Error)?) -> Void) { reply(nil, nil) }
    func handleNotification(withNamed name: Any?, reply: @escaping ((any Error)?) -> Void) { reply(nil) }

    static func fallbackUUID(display: UInt32) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012x", display)) ?? UUID()
    }
}

/// Pushes fresh view models to System Settings when the library changes.
/// Based on Phosphene (MIT).
enum SettingsPush {
    private struct Weak { weak var handler: XPCHandler? }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [Weak] = []

    static func register(_ handler: XPCHandler) {
        lock.lock(); defer { lock.unlock() }
        handlers.removeAll { $0.handler == nil }
        handlers.append(Weak(handler: handler))
    }

    static func unregister(_ handler: XPCHandler) {
        lock.lock(); defer { lock.unlock() }
        handlers.removeAll { $0.handler == nil || $0.handler === handler }
    }

    static func push() {
        guard let models = SettingsModels.build() else { return }
        for proxy in proxies() {
            proxy.updateSettingsViewModels(models) { error in
                if let error { extLog("Ustawienia: aktualizacja nie powiodła się: \(error)") }
            }
        }
    }

    static func proxies() -> [any WallpaperExtensionProxyXPCProtocol] {
        lock.lock(); defer { lock.unlock() }
        return handlers.compactMap { $0.handler?.agentProxy }
    }
}

/// The picture on the login screen after a restart (FileVault) is a snapshot
/// WallpaperAgent stores on the Preboot volume. The agent takes a new one when
/// the choice in System Settings changes, but "Jak na pulpicie" stays the same
/// choice while its scene changes, so the extension says its snapshots are old.
/// The agent only marks the picture then, and takes the new one the next time it
/// checks its wallpapers (display sleep, lock, System Settings closing).
enum SnapshotRefresh {
    static let currentID = "current"
    private static let storedKey = "loginPictureScene"
    private static let queue = DispatchQueue(label: "local.scenka.wallpaper.snapshots", qos: .utility)
    nonisolated(unsafe) private static var pending: DispatchWorkItem?
    nonisolated(unsafe) private static var asked: String?

    private static func scene(_ item: WallpaperItem?) -> String? {
        guard let item, item.id == currentID else { return nil }
        return "\(item.video)|\(item.fit.mode)|\(item.fit.anchorX)|\(item.fit.anchorY)"
    }

    /// Call when a surface shows `item` (previews too: the desktop's own surface is
    /// marked as one while System Settings is open). Asks once for each new scene of
    /// "Jak na pulpicie": storing the picture updates the Preboot volume, so a
    /// login with the same scene as before must not repeat it.
    static func shown(_ item: WallpaperItem?) {
        guard let scene = scene(item) else { return }
        queue.async {
            pending?.cancel()
            pending = nil
            guard asked != scene, UserDefaults.standard.string(forKey: storedKey) != scene else { return }
            // Time for the new video to load, and for a quick series of changes to end.
            let work = DispatchWorkItem {
                let proxies = SettingsPush.proxies()
                guard !proxies.isEmpty else { return }
                asked = scene
                extLog("Migawki: proszę system o nowe (połączeń: \(proxies.count))")
                for proxy in proxies {
                    proxy.invalidateSnapshots { error in
                        if let error { extLog("Migawki: \(error)") }
                    }
                }
            }
            pending = work
            queue.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }

    /// The agent took a snapshot. Only this ends the asking: a request alone can
    /// fail, and then the next start of the extension has to ask again.
    static func delivered(_ item: WallpaperItem?) {
        guard let scene = scene(item) else { return }
        queue.async {
            guard asked == scene else { return }
            UserDefaults.standard.set(scene, forKey: storedKey)
            extLog("Migawki: system pobrał nową")
        }
    }
}

/// Reads Apple's private request types with `Mirror`.
enum RequestParser {
    struct Destination {
        var size = CGSize(width: 2560, height: 1440)
        var scale: CGFloat = 2
        var displayID: UInt32?
        var isPreview = false
    }

    static func destination(_ request: Any?) -> Destination {
        destinationIfPresent(request) ?? Destination()
    }

    static func destinationIfPresent(_ request: Any?) -> Destination? {
        guard let request, let raw = find("destination", in: request) else { return nil }
        var result = Destination()
        var found = false
        for child in Mirror(reflecting: raw).children {
            switch child.label {
            case "size": if let size = child.value as? CGSize { result.size = size; found = true }
            case "scaleFactor": if let scale = child.value as? CGFloat { result.scale = scale }
            case "directDisplayID": result.displayID = child.value as? UInt32
            default: break
            }
        }
        if let preview = find("isPreview", in: request) as? Bool { result.isPreview = preview }
        return found ? result : nil
    }

    /// Our choice id, stored in the descriptor's `configuration`.
    static func choice(_ request: Any?) -> String? {
        guard let request else { return nil }
        if let descriptor = find("descriptor", in: request) {
            for child in Mirror(reflecting: descriptor).children where child.label == "configuration" {
                if let data = child.value as? Data, !data.isEmpty { return String(data: data, encoding: .utf8) }
            }
        }
        let text = String(describing: request)
        if let range = text.range(of: "identifier: \"") {
            let rest = text[range.upperBound...]
            if let end = rest.firstIndex(of: "\"") { return String(rest[..<end]) }
        }
        return nil
    }

    static func presentationMode(_ request: Any?) -> String? {
        request.flatMap { find("presentationMode", in: $0) }.map(caseName)
    }

    static func activityState(_ request: Any?) -> String? {
        request.flatMap { find("activityState", in: $0) }.map(caseName)
    }

    static func wallpaperUUID(_ id: Any?) -> UUID? {
        guard let id else { return nil }
        return searchUUID(id, depth: 0)
    }

    private static func searchUUID(_ value: Any, depth: Int) -> UUID? {
        guard depth < 8 else { return nil }
        if let uuid = value as? UUID { return uuid }
        for child in Mirror(reflecting: value).children {
            if let found = searchUUID(child.value, depth: depth + 1) { return found }
        }
        return nil
    }

    static func find(_ label: String, in value: Any, depth: Int = 0) -> Any? {
        guard depth < 6 else { return nil }
        for child in Mirror(reflecting: value).children {
            if child.label == label { return child.value }
            if let found = find(label, in: child.value, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func caseName(_ value: Any) -> String {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .enum, let label = mirror.children.first?.label { return label }
        if mirror.displayStyle == .optional, let inner = mirror.children.first?.value { return caseName(inner) }
        return String(describing: value)
    }
}
