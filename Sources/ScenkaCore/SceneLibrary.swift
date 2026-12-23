import Foundation

/// Library of scenes: the bundled ones plus the user's (`~/Library/Application Support/Scenka/Scenes`).
/// A user scene with the same `id` as a bundled one replaces it.
public final class SceneLibrary {
    public private(set) var scenes: [ScenePackage] = []
    /// Folders whose `scene.json` could not be read, with the reason.
    public private(set) var problems: [String] = []
    /// Called after the user's scenes folder changes on disk.
    public var onChange: (() -> Void)?

    private let bundledRoot: URL?
    private let userRoot: URL
    private var watcher: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?

    public init(bundledRoot: URL?, userRoot: URL) {
        self.bundledRoot = bundledRoot
        self.userRoot = userRoot
    }

    public func reload() {
        var found: [ScenePackage] = []
        var problems: [String] = []
        let roots: [(URL, Bool)] = [bundledRoot.map { ($0, true) }, (userRoot, false)].compactMap { $0 }
        let fm = FileManager.default

        for (root, bundled) in roots {
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for dir in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let manifestURL = dir.appendingPathComponent("scene.json")
                guard fm.fileExists(atPath: manifestURL.path) else { continue }
                do {
                    let data = try Data(contentsOf: manifestURL)
                    let manifest = try JSONDecoder().decode(SceneManifest.self, from: data)
                    found.append(ScenePackage(manifest: manifest, folder: dir, isBundled: bundled))
                } catch {
                    problems.append("\(dir.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }

        // A later scene (user) with the same id replaces an earlier one (bundled), keeping its position.
        var byID: [String: ScenePackage] = [:]
        var order: [String] = []
        for pkg in found {
            if byID[pkg.id] == nil { order.append(pkg.id) }
            byID[pkg.id] = pkg
        }
        scenes = order.compactMap { byID[$0] }
        self.problems = problems
    }

    public func scene(id: String) -> ScenePackage? {
        scenes.first { $0.id == id }
    }

    /// Watches the user's scenes folder: adding or removing a scene folder reloads the library.
    public func startWatching() {
        guard watcher == nil else { return }
        let fd = open(userRoot.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .link], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleReload() }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reload()
            self.onChange?()
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
}
