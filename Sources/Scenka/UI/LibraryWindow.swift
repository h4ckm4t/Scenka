import AppKit
import ScenkaCore
import SwiftUI
import UniformTypeIdentifiers

/// The library window: every scene as a card with its picture, grouped by
/// where it comes from. A click puts the scene on the desktop; a video file
/// dropped on the window opens the import window with it.
@MainActor
final class LibraryWindowController: NSObject, NSWindowDelegate {
    static let shared = LibraryWindowController()

    weak var engine: WallpaperEngine?
    private var window: NSWindow?
    private var model: LibraryModel?

    func show(section: LibraryModel.Section? = nil) {
        if let window, let model {
            if let section { model.section = section }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let engine else { return }
        let model = LibraryModel(engine: engine)
        if let section { model.section = section }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1140, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Biblioteka Scenki"
        window.contentMinSize = NSSize(width: 840, height: 520)
        window.contentView = NSHostingView(rootView: LibraryView(model: model))
        window.isReleasedWhenClosed = false
        window.delegate = self
        if !window.setFrameUsingName("ScenkaLibrary") { window.center() }
        window.setFrameAutosaveName("ScenkaLibrary")
        self.window = window
        self.model = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Test aid: the window as PNGs in the snapshots folder (AppKit's picture
    /// and SwiftUI's own rendering, which has the text).
    func writeSnapshot() {
        guard let view = window?.contentView, let model else { return }
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: Paths.snapshots.appendingPathComponent("library-window.png"))
        }
        let renderer = ImageRenderer(content: LibraryView(model: model).frame(width: view.bounds.width, height: view.bounds.height))
        renderer.scale = 2
        if let image = renderer.cgImage {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                .write(to: Paths.snapshots.appendingPathComponent("library-window-swiftui.png"))
        }
        let cards = model.groups.reduce(0) { $0 + $1.items.count }
        Log.app.info("Migawka biblioteki: \(cards) kart, \(model.imageCount) podglądów, okno widoczne: \(self.window?.occlusionState.contains(.visible) == true)")
    }

    func windowWillClose(_ notification: Notification) {
        model?.detach()
        model = nil
        window = nil
    }
}

/// One card in the library.
struct LibraryItem: Identifiable, Hashable {
    enum Download: Hashable {
        case notNeeded, remote, downloading(Double), local
    }

    let id: String
    let sceneID: String
    let presetID: String?
    /// The Apple film, for cards of the Apple catalog.
    let shot: String?
    let title: String
    let subtitle: String
    let category: SceneCategory
    let thumbnail: SceneThumbnails.Source?
    let isUserScene: Bool
    let isVideo: Bool
    /// The page the scene came from (YouTube…), for "Otwórz stronę źródła".
    let link: String?
    var download: Download = .notNeeded
    var isCurrent = false
    /// The card has dimming or blur of its own.
    var hasEffects = false
    /// Animations: the video loop for the lock screen.
    var recording: SceneBaker.State?
}

struct LibraryGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let items: [LibraryItem]
}

@MainActor
final class LibraryModel: ObservableObject {
    enum Section: Hashable {
        case all
        case category(SceneCategory)
    }

    @Published var section: Section = .all {
        didSet { if section != oldValue { rebuild() } }
    }
    @Published var search = "" {
        didSet { if search != oldValue { rebuild() } }
    }
    /// The display a click puts the scene on; nil = every display.
    @Published var target: String?
    @Published private(set) var groups: [LibraryGroup] = []
    @Published private(set) var counts: [SceneCategory: Int] = [:]
    @Published private(set) var images: [String: NSImage] = [:]
    var imageCount: Int { images.count }
    @Published private(set) var statusLine = ""
    @Published var hovered: String?
    @Published var dropTargeted = false
    @Published var notice: String?

    let engine: WallpaperEngine
    private var observers: [NSObjectProtocol] = []
    private var requested: Set<String> = []

    init(engine: WallpaperEngine) {
        self.engine = engine
        SceneThumbnails.shared.library = engine.library
        let center = NotificationCenter.default
        for name in [WallpaperEngine.stateDidChange, AerialStore.changed, SceneBaker.changed] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuild() }
            })
        }
        rebuild()
        prefetchRenderedThumbnails()
    }

    /// Scenes drawn in code get their pictures rendered in the background right
    /// away (web ones take a few seconds each), so scrolling finds them ready.
    private func prefetchRenderedThumbnails() {
        for group in groups {
            for item in group.items where item.category == .animations { loadImage(item) }
        }
        guard section == .all else { return }
        let saved = section
        section = .category(.animations)
        for group in groups {
            for item in group.items { loadImage(item) }
        }
        section = saved
    }

    func detach() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    var displays: [WallpaperEngine.DisplayInfo] { engine.displayList }

    var targetTitle: String {
        guard let target, let display = displays.first(where: { $0.uuid == target }) else { return "Wszystkie monitory" }
        return display.name
    }

    var sectionTitle: String {
        switch section {
        case .all: return "Wszystkie sceny"
        case .category(let category): return category.title
        }
    }

    /// The sidebar: the built-in sources always, the user's own when they have something (YouTube always).
    var sidebarCategories: [SceneCategory] {
        SceneCategory.allCases.filter { !$0.isUserContent || [.youtube, .shaders, .sites, .pixabay].contains($0) || (counts[$0] ?? 0) > 0 }
    }

    // MARK: - Cards

    func rebuild() {
        let library = engine.library
        let store = AerialStore.shared
        let current = currentKeys()
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var byCategory: [SceneCategory: [LibraryGroup]] = [:]
        var counts: [SceneCategory: Int] = [:]

        // Animations: a card per preset, a group per scene.
        for pkg in library.scenes where pkg.category == .animations {
            let kind = pkg.manifest.kind == .metal ? "Metal" : "WebGL"
            let presets: [ScenePreset?] = pkg.presets.isEmpty ? [nil] : pkg.presets
            let items = presets.map { preset -> LibraryItem in
                let presetID = preset?.id ?? pkg.defaultPresetID
                var recording: SceneBaker.State?
                var subtitle = "\(pkg.title) · \(kind)"
                if SceneBaker.canRecord(pkg) {
                    let state = SceneBaker.shared.state(SceneBaker.Job(sceneID: pkg.id, presetID: presetID ?? "default"))
                    recording = state
                    switch state {
                    case .ready: subtitle += " · na ekranie blokady"
                    case .recording(let f): subtitle += " · nagrywam \(Int(f * 100))%"
                    case .queued: subtitle += " · czeka na nagranie"
                    case .none: break
                    }
                }
                return LibraryItem(id: "preset:\(pkg.id)/\(presetID ?? "")", sceneID: pkg.id, presetID: presetID, shot: nil,
                                   title: preset?.title ?? pkg.title, subtitle: subtitle, category: .animations,
                                   thumbnail: .render(sceneID: pkg.id, presetID: presetID), isUserScene: !pkg.isBundled,
                                   isVideo: false, link: nil, recording: recording)
            }
            counts[.animations, default: 0] += items.count
            byCategory[.animations, default: []].append(LibraryGroup(id: "scene:\(pkg.id)", title: pkg.title, items: items))
        }

        // Apple films: the whole catalog in its own section (or when searching),
        // otherwise the presets and the films already on disk.
        if let apple = library.scenes.first(where: { $0.category == .apple }) {
            let catalog = store.catalog
            counts[.apple] = catalog.count
            let presetShots = apple.presets.compactMap { $0.values?["asset"]?.queryString }
            func card(_ entry: AerialStore.CatalogEntry) -> LibraryItem {
                var download: LibraryItem.Download = .remote
                var state = "pobierze się przy wyborze"
                if let fraction = store.downloads[entry.shotID] {
                    download = .downloading(fraction)
                    state = "pobieram \(Int(fraction * 100))%"
                } else if store.localFile(entry.shotID) != nil {
                    download = .local
                    state = "na dysku"
                }
                let poster = AerialStore.cacheFolder.appendingPathComponent("\(entry.shotID).jpg")
                let still = FileManager.default.fileExists(atPath: poster.path) ? poster : store.thumbnail(entry.shotID)
                return LibraryItem(id: "aerial:\(entry.shotID)", sceneID: apple.id, presetID: nil, shot: entry.shotID,
                                   title: entry.name, subtitle: "\(entry.group) · \(state)", category: .apple,
                                   thumbnail: still.map { .file($0) }, isUserScene: false, isVideo: true, link: nil,
                                   download: download)
            }
            if section == .category(.apple) || !query.isEmpty {
                var order: [String] = []
                var grouped: [String: [LibraryItem]] = [:]
                for entry in catalog {
                    if grouped[entry.group] == nil { order.append(entry.group) }
                    grouped[entry.group, default: []].append(card(entry))
                }
                byCategory[.apple] = order.map { LibraryGroup(id: "apple:\($0)", title: $0, items: grouped[$0] ?? []) }
            } else {
                let picked = catalog.filter { presetShots.contains($0.shotID) || store.localFile($0.shotID) != nil }
                    .sorted { (presetShots.firstIndex(of: $0.shotID) ?? 99) < (presetShots.firstIndex(of: $1.shotID) ?? 99) }
                byCategory[.apple] = [LibraryGroup(id: "apple:picked", title: "Filmy Apple", items: picked.map(card))]
            }
        }

        // The user's own scenes: one group per source, alphabetically.
        for category in SceneCategory.allCases where category.isUserContent {
            let scenes = library.scenes.filter { $0.category == category }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            counts[category] = scenes.count
            guard !scenes.isEmpty else { continue }
            let items = scenes.map { pkg -> LibraryItem in
                let thumb = pkg.manifest.thumbnail.map { pkg.url(for: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                var source: SceneThumbnails.Source?
                if let thumb { source = .file(thumb) } else if pkg.manifest.kind == .video, let video = pkg.entryURL { source = .videoFrame(video) }
                return LibraryItem(id: "scene:\(pkg.id)", sceneID: pkg.id, presetID: nil, shot: nil, title: pkg.title,
                                   subtitle: subtitle(for: pkg), category: category, thumbnail: source,
                                   isUserScene: !pkg.isBundled, isVideo: true,
                                   link: pkg.manifest.source?.url.flatMap { $0.hasPrefix("http") ? $0 : nil },
                                   download: streamDownload(pkg))
            }
            byCategory[category] = [LibraryGroup(id: "user:\(category.rawValue)", title: category.title, items: items)]
        }

        var groups: [LibraryGroup]
        switch section {
        case .all:
            // The user's own videos first, then the built-in scenes.
            let order = SceneCategory.allCases.filter(\.isUserContent) + SceneCategory.allCases.filter { !$0.isUserContent }
            groups = order.flatMap { byCategory[$0] ?? [] }
        case .category(let category):
            groups = byCategory[category] ?? []
        }
        groups = groups.compactMap { group in
            var items = group.items
            if !query.isEmpty {
                items = items.filter {
                    $0.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                        || $0.subtitle.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
            }
            for index in items.indices {
                items[index].isCurrent = current.contains(items[index].id)
                if !engine.config.effects.isEmpty {
                    let item = items[index]
                    let selection = SceneSelection(sceneID: item.sceneID, presetID: item.presetID,
                                                   overrides: item.shot.map { ["asset": .string($0)] })
                    items[index].hasEffects = engine.config.effects[engine.effectsKey(selection)] != nil
                }
            }
            return items.isEmpty ? nil : LibraryGroup(id: group.id, title: group.title, items: items)
        }
        self.groups = groups
        self.counts = counts

        var status = "Na pulpicie: \(engine.title(of: engine.config.defaultSelection))"
        if let reason = engine.pauseReason { status += " · wstrzymane (\(reason))" }
        statusLine = status
    }

    /// A whole video played from the network: whether its copy is on disk.
    private func streamDownload(_ pkg: ScenePackage) -> LibraryItem.Download {
        guard pkg.manifest.kind == .stream, !pkg.manifest.isLiveStream else { return .notNeeded }
        switch StreamCache.shared.state(for: pkg.id) {
        case .ready: return .local
        case .downloading(let fraction): return .downloading(fraction)
        default: return pkg.manifest.stream?.cache == false ? .notNeeded : .remote
        }
    }

    private func streamNote(_ pkg: ScenePackage) -> String? {
        guard pkg.manifest.kind == .stream, !pkg.manifest.isLiveStream else { return nil }
        switch StreamCache.shared.state(for: pkg.id) {
        case .ready: return "cały film, na dysku"
        case .downloading(let fraction): return "cały film, zapisuję \(Int(fraction * 100))%"
        case .tooLarge: return "cały film z sieci (za duży na dysk)"
        default: return "cały film z sieci"
        }
    }

    private func subtitle(for pkg: ScenePackage) -> String {
        let source = pkg.manifest.source
        if let note = streamNote(pkg) {
            return [pkg.category == .youtube ? "YouTube" : source?.type.capitalized, note].compactMap { $0 }.joined(separator: " · ")
        }
        switch pkg.category {
        case .youtube: return source?.author.map { "YouTube · \($0)" } ?? "YouTube"
        case .live: return "Na żywo · " + (source?.author ?? source?.type ?? "transmisja")
        case .files: return "Plik wideo"
        case .shaders: return ["Shadertoy", source?.author].compactMap { $0 }.joined(separator: " · ")
        case .sites: return WallpaperSite.site(id: source?.type)?.name ?? "Strona z tapetami"
        case .pixabay: return ["Pixabay", source?.author].compactMap { $0 }.joined(separator: " · ")
        case .online: return [source?.type.capitalized, source?.author].compactMap { $0 }.joined(separator: " · ")
        default: return pkg.title
        }
    }

    /// Ids of the cards that are on a display now.
    private func currentKeys() -> Set<String> {
        var keys: Set<String> = []
        let selections = engine.displayList.compactMap(\.selection)
        for selection in selections.isEmpty ? [engine.config.defaultSelection] : selections {
            guard let pkg = engine.library.scene(id: selection.sceneID) else { continue }
            switch pkg.category {
            case .apple:
                if let shot = engine.aerialShot(of: selection) { keys.insert("aerial:\(shot)") }
            case .animations:
                keys.insert("preset:\(pkg.id)/\(selection.presetID ?? pkg.defaultPresetID ?? "")")
            default:
                keys.insert("scene:\(pkg.id)")
            }
        }
        return keys
    }

    func loadImage(_ item: LibraryItem) {
        guard let source = item.thumbnail, !requested.contains(item.id) else { return }
        requested.insert(item.id)
        SceneThumbnails.shared.image(source) { [weak self] image in
            guard let self, let image else { return }
            self.images[item.id] = image
        }
    }

    // MARK: - Actions

    func activate(_ item: LibraryItem, display: String? = nil) {
        let displayUUID = display ?? target
        if let shot = item.shot {
            engine.setAerial(shot, displayUUID: displayUUID)
        } else {
            engine.setScene(item.sceneID, preset: item.presetID, displayUUID: displayUUID)
        }
    }

    func setFit(_ mode: FitMode, for item: LibraryItem) {
        var fit = engine.fit(for: item.sceneID)
        fit.mode = mode
        engine.setFit(fit, for: item.sceneID)
    }

    func fitMode(of item: LibraryItem) -> FitMode { engine.fit(for: item.sceneID).mode }

    func record(_ item: LibraryItem) {
        SceneBaker.shared.record(SceneBaker.Job(sceneID: item.sceneID, presetID: item.presetID ?? "default"))
    }

    func download(_ shot: String) {
        AerialStore.shared.fetch(shot, fallbackURL: nil) { _ in }
    }

    func removeDownload(_ shot: String) {
        if let current = engine.aerialShot(of: engine.config.defaultSelection), current == shot {
            notice = "Ten film jest teraz na pulpicie: najpierw wybierz inną scenę."
            return
        }
        AerialStore.shared.removeDownload(shot)
    }

    func reveal(_ item: LibraryItem) {
        guard let pkg = engine.library.scene(id: item.sceneID) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([pkg.folder])
    }

    func delete(_ item: LibraryItem) {
        guard let pkg = engine.library.scene(id: item.sceneID), !pkg.isBundled else { return }
        let alert = NSAlert()
        alert.messageText = "Usunąć scenę „\(pkg.title)”?"
        alert.informativeText = "Folder sceny trafi do Kosza, więc można go jeszcze przywrócić."
        alert.addButton(withTitle: "Przenieś do Kosza")
        alert.addButton(withTitle: "Anuluj")
        if alert.runModal() == .alertFirstButtonReturn {
            engine.deleteUserScene(pkg.id)
        }
    }

    func addFromYouTube() {
        ImportWindowController.shared.show()
    }

    func addShader() {
        ShadertoyWindowController.shared.show()
    }

    func openSites() {
        WallpaperSitesWindowController.shared.show()
    }

    func openPixabay() {
        PixabayWindowController.shared.show()
    }

    func addFile() {
        let panel = NSOpenPanel()
        panel.title = "Wybierz film na tapetę"
        panel.allowedContentTypes = Self.videoTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            ImportWindowController.shared.show(file: url)
        }
    }

    static let videoTypes: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        + ["mkv", "webm", "avi", "m4v"].compactMap { UTType(filenameExtension: $0) }

    nonisolated static func isVideoFile(_ url: URL) -> Bool {
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()),
           type.conforms(to: .movie) || type.conforms(to: .video) { return true }
        return ["mkv", "webm", "avi", "m4v", "mov", "mp4"].contains(url.pathExtension.lowercased())
    }

    /// A file dropped on the window: the import window with that file.
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard let first = files.first else { return false }
        let extra = files.count - 1
        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var url: URL?
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            if let direct = item as? URL { url = direct }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let url else { return }
                    guard Self.isVideoFile(url) else {
                        self.notice = "„\(url.lastPathComponent)” nie wygląda na plik wideo."
                        return
                    }
                    self.notice = extra > 0 ? "Dodaję „\(url.lastPathComponent)”; pozostałe pliki upuść po kolei." : nil
                    ImportWindowController.shared.show(file: url)
                }
            }
        }
        return true
    }
}

struct LibraryView: View {
    @ObservedObject var model: LibraryModel

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 330), spacing: 16, alignment: .top)]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 206)
                .background(Color.primary.opacity(0.035))
            Divider()
            VStack(spacing: 0) {
                toolbar
                Divider()
                grid
                Divider()
                statusBar
            }
        }
        .frame(minWidth: 840, minHeight: 520)
        .onDrop(of: [UTType.fileURL], isTargeted: $model.dropTargeted) { providers in
            model.handleDrop(providers)
        }
        .overlay(dropOverlay)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            sidebarRow(.all, title: "Wszystkie", symbol: "square.grid.2x2", count: nil)
            Text("Źródła")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 12)
                .padding(.leading, 10)
                .padding(.bottom, 2)
            ForEach(model.sidebarCategories, id: \.self) { category in
                sidebarRow(.category(category), title: category.title, symbol: category.symbol, count: model.counts[category] ?? 0)
            }
            Spacer()
            Button { model.addFromYouTube() } label: {
                Label("Dodaj z YouTube…", systemImage: "play.rectangle")
            }
            .buttonStyle(.link)
            .padding(.leading, 10)
            Button { model.addFile() } label: {
                Label("Dodaj film z dysku…", systemImage: "folder")
            }
            .buttonStyle(.link)
            .padding(.leading, 10)
            Button { model.addShader() } label: {
                Label("Dodaj shader…", systemImage: "wand.and.stars")
            }
            .buttonStyle(.link)
            .padding(.leading, 10)
            Button { model.openSites() } label: {
                Label("Tapety ze stron…", systemImage: "photo.on.rectangle.angled")
            }
            .buttonStyle(.link)
            .padding(.leading, 10)
            Button { model.openPixabay() } label: {
                Label("Filmy z Pixabay…", systemImage: "leaf")
            }
            .buttonStyle(.link)
            .padding(.leading, 10)
            .padding(.bottom, 10)
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
    }

    private func sidebarRow(_ section: LibraryModel.Section, title: String, symbol: String, count: Int?) -> some View {
        let selected = model.section == section
        return HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 18)
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            Text(title)
            Spacer()
            if let count {
                Text("\(count)").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { model.section = section }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 12) {
            Text(model.sectionTitle).font(.title2.bold())
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Szukaj scen i filmów", text: $model.search)
                    .textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button { model.search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))
            .frame(width: 250)
            if model.displays.count > 1 {
                Menu {
                    Button("Wszystkie monitory") { model.target = nil }
                    ForEach(model.displays, id: \.uuid) { display in
                        Button(display.name) { model.target = display.uuid }
                    }
                } label: {
                    Label(model.targetTitle, systemImage: "display")
                }
                .frame(width: 200)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    // MARK: Grid

    private var grid: some View {
        ScrollView {
            if model.groups.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                    ForEach(model.groups) { group in
                        Section(header: groupHeader(group)) {
                            ForEach(group.items) { item in
                                card(item)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
        }
    }

    private func groupHeader(_ group: LibraryGroup) -> some View {
        HStack {
            Text(group.title).font(.headline)
            Text("\(group.items.count)").foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 12) {
            if !model.search.isEmpty {
                Text("Nic nie pasuje do „\(model.search)”.").foregroundStyle(.secondary)
            } else if case .category(let category) = model.section, category == .youtube {
                Image(systemName: "play.rectangle").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Nie masz jeszcze filmów z YouTube.").font(.headline)
                Button("Dodaj z YouTube…") { model.addFromYouTube() }
            } else if case .category(let category) = model.section, category == .shaders {
                Image(systemName: "wand.and.stars").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Nie masz jeszcze shaderów.").font(.headline)
                Text("Animacje ze Shadertoy: z linku (z kluczem API) albo z wklejonego kodu.").foregroundStyle(.secondary)
                Button("Dodaj shader…") { model.addShader() }
            } else if case .category(let category) = model.section, category == .sites {
                Image(systemName: "photo.on.rectangle.angled").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Nie masz jeszcze tapet ze stron.").font(.headline)
                Text("MoeWalls i MotionBGs: otwórz tapetę, kliknij jej przycisk pobierania, a Scenka doda film.").foregroundStyle(.secondary)
                Button("Otwórz strony z tapetami…") { model.openSites() }
            } else if case .category(let category) = model.section, category == .pixabay {
                Image(systemName: "leaf").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Nie masz jeszcze filmów z Pixabay.").font(.headline)
                Text("Darmowe filmy: przyroda, miasta, kosmos, tła. Potrzebny Twój darmowy klucz API Pixabay.").foregroundStyle(.secondary)
                Button("Szukaj filmów na Pixabay…") { model.openPixabay() }
            } else {
                Text("Pusto.").foregroundStyle(.secondary)
            }
        }
    }

    private func card(_ item: LibraryItem) -> some View {
        let hovered = model.hovered == item.id
        return VStack(alignment: .leading, spacing: 5) {
            Color.black
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay(thumbnail(item))
                .overlay(alignment: .topLeading) { badges(item) }
                .overlay(alignment: .bottom) { progress(item) }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(item.isCurrent ? Color.accentColor : Color.primary.opacity(hovered ? 0.45 : 0.12),
                                lineWidth: item.isCurrent ? 3 : 1)
                )
                .shadow(color: .black.opacity(hovered ? 0.35 : 0), radius: 6, y: 2)
                .scaleEffect(hovered ? 1.015 : 1)
                .animation(.easeOut(duration: 0.12), value: hovered)
            Text(item.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text(item.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil }
        }
        .onTapGesture { model.activate(item) }
        .contextMenu { contextMenu(item) }
        .onAppear { model.loadImage(item) }
        .help(item.isCurrent ? "\(item.title) (na pulpicie)" : "Kliknij, żeby ustawić „\(item.title)” jako tapetę")
    }

    @ViewBuilder
    private func thumbnail(_ item: LibraryItem) -> some View {
        if let image = model.images[item.id] {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            VStack(spacing: 6) {
                Image(systemName: item.category.symbol).font(.system(size: 26))
                if item.category == .animations {
                    Text("przygotowuję podgląd…").font(.caption2)
                }
            }
            .foregroundStyle(.white.opacity(0.4))
        }
    }

    private func badges(_ item: LibraryItem) -> some View {
        HStack(spacing: 4) {
            if item.isCurrent { badge("Na pulpicie", color: .accentColor) }
            if item.hasEffects {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(Circle().fill(Color.black.opacity(0.55)))
                    .help("Ma własne efekty obrazu (przyciemnienie, rozmycie)")
            }
            if item.category == .live { badge("● Na żywo", color: .red) }
            if item.recording == .ready {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(Circle().fill(Color.black.opacity(0.55)))
                    .help("Nagrana: działa też na ekranie blokady i jako wygaszacz")
            }
            if item.download == .remote {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(Circle().fill(Color.black.opacity(0.55)))
            }
        }
        .padding(6)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.9)))
    }

    @ViewBuilder
    private func progress(_ item: LibraryItem) -> some View {
        if case .recording(let fraction) = item.recording {
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .padding(8)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
        } else if case .downloading(let fraction) = item.download {
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .padding(8)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
        }
    }

    @ViewBuilder
    private func contextMenu(_ item: LibraryItem) -> some View {
        Button("Ustaw jako tapetę") { model.activate(item) }
        if model.displays.count > 1 {
            Button("Na wszystkich monitorach") { model.activate(item, display: nil) }
            ForEach(model.displays, id: \.uuid) { display in
                Button("Tylko na: \(display.name)") { model.activate(item, display: display.uuid) }
            }
        }
        Button("Efekty obrazu…") {
            if !item.isCurrent { model.activate(item) }
            MainActor.assumeIsolated { SettingsWindowController.shared.show() }
        }
        if let recording = item.recording {
            Divider()
            switch recording {
            case .none: Button("Nagraj na ekran blokady i wygaszacz") { model.record(item) }
            case .queued: Button("Czeka na nagranie…") {}.disabled(true)
            case .recording(let f): Button("Nagrywam… \(Int(f * 100))%") {}.disabled(true)
            case .ready: Button("✓ Nagrana na ekran blokady") {}.disabled(true)
            }
        }
        if item.isVideo {
            Divider()
            let mode = model.fitMode(of: item)
            Button((mode == .fill ? "✓ " : "") + "Wypełnij ekran (przytnij brzegi)") { model.setFit(.fill, for: item) }
            Button((mode == .fitBlur ? "✓ " : "") + "Cały kadr na rozmytym tle") { model.setFit(.fitBlur, for: item) }
        }
        if let shot = item.shot {
            Divider()
            if item.download == .remote {
                Button("Pobierz teraz") { model.download(shot) }
            }
            if AerialStore.shared.ownFile(shot) != nil {
                Button("Usuń pobrany film (zwolnij miejsce)") { model.removeDownload(shot) }
            }
        }
        if let link = item.link, let url = URL(string: link) {
            Divider()
            Button("Otwórz stronę źródła") { NSWorkspace.shared.open(url) }
        }
        if item.isUserScene {
            Divider()
            Button("Pokaż w Finderze") { model.reveal(item) }
            Button("Usuń scenę…") { model.delete(item) }
        }
    }

    // MARK: Status bar and drop

    private var statusBar: some View {
        HStack(spacing: 10) {
            Text(model.notice ?? model.statusLine)
                .font(.callout)
                .foregroundStyle(model.notice == nil ? Color.secondary : Color.orange)
                .lineLimit(1)
            Spacer()
            Text("Kliknij kartę, żeby ustawić tapetę · upuść tu plik wideo, żeby go dodać")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private var dropOverlay: some View {
        if model.dropTargeted {
            ZStack {
                Color.accentColor.opacity(0.08)
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(12)
                Text("Upuść plik wideo, żeby dodać go jako scenę")
                    .font(.title3.bold())
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
            }
            .allowsHitTesting(false)
        }
    }
}
