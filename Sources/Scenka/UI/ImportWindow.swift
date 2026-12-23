import AppKit
import AVFoundation
import ScenkaCore
import SwiftUI

/// "Dodaj z YouTube…": paste a link (YouTube, Vimeo and anything else yt-dlp
/// knows), check it, choose the part and how it fits the screen, import.
/// Also opened by `scenka://import?url=…&t=…` from the browser bookmarklet,
/// always prefilled and waiting for confirmation, never downloading by itself.
@MainActor
final class ImportWindowController: NSObject, NSWindowDelegate {
    static let shared = ImportWindowController()

    private var window: NSWindow?
    private var model: ImportModel?
    weak var engine: WallpaperEngine?

    /// `source`: the page a downloaded file came from (wallpaper sites).
    func show(link: String? = nil, start: Double? = nil, file: URL? = nil, source: SceneSource? = nil) {
        if let window, let model {
            if model.phase != .importing {
                if let file {
                    model.prefill(file: file, source: source)
                } else if let link {
                    model.prefill(link: link, start: start, probe: ImportModel.isKnownVideoSite(link))
                }
            }
            window.title = model.windowTitle
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = ImportModel(engine: engine)
        model.onClose = { [weak self] in self?.window?.close() }
        if let file {
            model.prefill(file: file, source: source)
        } else if let link {
            model.prefill(link: link, start: start, probe: ImportModel.isKnownVideoSite(link))
        } else {
            Task { @MainActor [weak model] in
                guard let copied = await Self.linkOnClipboard(), let model,
                      model.link.isEmpty, model.file == nil else { return }
                model.prefill(link: copied, start: nil, probe: false)
            }
        }
        let hosting = NSHostingView(rootView: ImportView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = model.windowTitle
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        self.model = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// A link on the clipboard. Since macOS 15.4 the system first says whether
    /// the clipboard holds a web address without handing over its contents, so
    /// anything else there (a password, a message) is never read.
    static func linkOnClipboard() async -> String? {
        let board = NSPasteboard.general
        if #available(macOS 15.4, *) {
            guard let found = try? await board.detectedPatterns(for: [\.probableWebURL]),
                  found.contains(\.probableWebURL) else { return nil }
        }
        guard let text = board.string(forType: .string), ImportModel.looksLikeLink(text) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Test aid: "Dodaj", as if clicked; the window's fields to the log.
    func testStart() {
        guard let model else { return }
        Log.app.info("Import test: „\(model.title, privacy: .public)” · \(model.windowTitle, privacy: .public) · faza \(String(describing: model.phase), privacy: .public)")
        model.startImport()
    }

    /// Test aid: the window's content as a PNG in the snapshots folder.
    func writeSnapshot() {
        guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = Paths.snapshots.appendingPathComponent("import-window.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        if let model {
            // SwiftUI's own rendering: text and images (controls show as placeholders).
            let renderer = ImageRenderer(content: ImportView(model: model).frame(height: view.bounds.height))
            renderer.scale = 2
            if let image = renderer.cgImage {
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: Paths.snapshots.appendingPathComponent("import-window-swiftui.png"))
            }
        }
        Log.app.info("Migawka okna importu: \(url.lastPathComponent, privacy: .public)")
    }

    func windowWillClose(_ notification: Notification) {
        model?.cancel()
        model = nil
        window = nil
    }
}

@MainActor
final class ImportModel: ObservableObject {
    enum Phase: Equatable {
        case idle, probing, ready, importing, done, failed
    }

    @Published var link = ""
    /// A video file from disk (dropped on the library or chosen there) instead of a link.
    @Published var file: URL?
    @Published var phase: Phase = .idle
    @Published var info: RemoteVideoInfo?
    @Published var thumbnail: NSImage? {
        didSet { thumbnailWithoutBars = thumbnail.flatMap(ThumbnailBars.cropped) }
    }
    /// The thumbnail with burnt-in black bars cut off, as the import will do.
    @Published private(set) var thumbnailWithoutBars: NSImage?
    @Published var title = ""
    @Published var fromText = "0:00"
    @Published var toText = ""
    @Published var fitMode: FitMode = .fill
    @Published var anchorX = 0.5
    @Published var anchorY = 0.5
    @Published var smoothLoop = true
    @Published var removeBars = true
    @Published var setAsWallpaper = true
    /// The whole video played from the network in a loop instead of a downloaded fragment.
    @Published var wholeFromNetwork = false
    /// With `wholeFromNetwork`: keep a copy on disk for later loops and the lock screen.
    @Published var cacheStream = true
    @Published var stage: ImportStage?
    @Published var message: String?
    @Published var showBookmarklet = false

    var onClose: (() -> Void)?
    private let importer = VideoImporter()
    private var task: Task<Void, Never>?
    private var requestedStart: Double?
    private weak var engine: WallpaperEngine?

    /// Width / height of the screen the wallpaper will fill (the largest one).
    let screenAspect: Double = {
        let screen = NSScreen.screens.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        guard let frame = screen?.frame, frame.height > 0 else { return 16.0 / 9.0 }
        return frame.width / frame.height
    }()

    init(engine: WallpaperEngine?) {
        self.engine = engine
    }

    /// Sites whose links are checked as soon as a `scenka://import` link arrives;
    /// any other address waits for "Sprawdź" (a web page can send such a link).
    nonisolated static func isKnownVideoSite(_ link: String) -> Bool {
        guard let host = URL(string: link)?.host?.lowercased() else { return false }
        let sites = ["youtube.com", "youtu.be", "vimeo.com", "twitch.tv", "dailymotion.com"]
        return sites.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    nonisolated static func looksLikeLink(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count < 2000 && WebLink.isWeb(t)
    }

    func prefill(link: String, start: Double?, probe: Bool = true) {
        file = nil
        self.link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        requestedStart = start
        if probe { self.probe() }
    }

    /// The page a downloaded file came from; it becomes the scene's source.
    private var sourcePage: SceneSource?

    /// Where a downloaded file came from: a wallpaper site or Pixabay.
    var sourceName: String? {
        guard file != nil, let type = sourcePage?.type else { return nil }
        if let site = WallpaperSite.site(id: type) { return site.name }
        return type == Pixabay.sourceType ? "Pixabay" : nil
    }

    var windowTitle: String {
        if file == nil { return "Dodaj scenę z YouTube" }
        if sourcePage?.type == Pixabay.sourceType { return "Dodaj film z Pixabay" }
        return sourceName == nil ? "Dodaj film z dysku" : "Dodaj tapetę"
    }

    /// A video file: read its length and size, show it like a checked link.
    func prefill(file: URL, source: SceneSource? = nil) {
        task?.cancel()
        self.file = file
        sourcePage = source
        link = ""
        requestedStart = nil
        phase = .probing
        message = nil
        info = nil
        thumbnail = nil
        stage = .checking
        task = Task { [weak self] in
            do {
                let info = try await Self.describe(file)
                guard !Task.isCancelled else { return }
                self?.apply(info)
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error)
            }
        }
    }

    /// Switches back from a file to a link.
    func useLinkInstead() {
        task?.cancel()
        file = nil
        sourcePage = nil
        info = nil
        thumbnail = nil
        phase = .idle
        message = nil
        stage = nil
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Wybierz film na tapetę"
        panel.allowedContentTypes = LibraryModel.videoTypes
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { prefill(file: url) }
    }

    nonisolated static func describe(_ file: URL) async throws -> RemoteVideoInfo {
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first, duration > 0 else {
            throw NSError(domain: "Scenka", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "W pliku „\(file.lastPathComponent)” nie ma obrazu wideo, który macOS umie odczytać."])
        }
        let (size, transform, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        return .localFile(file, duration: duration, width: Int(abs(shown.width).rounded()),
                          height: Int(abs(shown.height).rounded()), fps: fps > 0 ? Double(fps) : nil)
    }

    private func loadFileThumbnail(_ file: URL, duration: Double) {
        Task { [weak self] in
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1280, height: 1280)
            let time = CMTime(seconds: duration * 0.3, preferredTimescale: 600)
            guard let image = try? await generator.image(at: time).image else { return }
            if self?.file == file {
                self?.thumbnail = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            }
        }
    }

    /// The picture the previews show: without black bars when they will be cut.
    var previewImage: NSImage? {
        removeBars ? (thumbnailWithoutBars ?? thumbnail) : thumbnail
    }

    var videoAspect: Double {
        if removeBars, let size = thumbnailWithoutBars?.size, size.height > 0 { return size.width / size.height }
        if let a = info?.aspect, a > 0 { return a }
        if let size = thumbnail?.size, size.height > 0 { return size.width / size.height }
        return 16.0 / 9.0
    }

    var duration: Double? { info?.duration }
    var isLive: Bool { info?.isLive == true }
    var busy: Bool { phase == .probing || phase == .importing }

    var range: (Double, Double)? {
        guard let start = TimeCode.parse(fromText), let end = TimeCode.parse(toText), end > start else { return nil }
        if let duration, end > duration + 0.5 { return nil }
        return (start, end)
    }

    var rangeNote: String {
        guard !isLive else { return "Transmisja na żywo: gra bez pobierania, adres odświeża się sam." }
        if wholeFromNetwork && file == nil {
            let length = duration.map { "(\(TimeCode.format($0))) " } ?? ""
            return "Cały film \(length)gra od razu z sieci, w pętli. " + (cacheStream
                ? "W tle zapisuje się na dysku, potem gra z pliku."
                : "Bez zapisu na dysku: każda pętla pobiera film od nowa.")
        }
        guard let (start, end) = range else { return "Podaj zakres, na przykład 0:00–0:30 (koniec po początku, w długości filmu)." }
        let length = end - start
        var text = "Pętla \(TimeCode.format(length)) "
        if length > 180 {
            text += "· długi fragment, plik będzie duży (ok. \(Int(length * 1.5)) MB)"
        } else if length < 4 {
            text += "· bardzo krótka pętla"
        } else {
            text += "· ok. \(max(1, Int(length * 1.4))) MB"
        }
        return text
    }

    func probe() {
        file = nil
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        // MoeWalls and MotionBGs hand out files only through their download buttons.
        if let page = WallpaperSite.link(link), let site = WallpaperSite.site(for: page) {
            WallpaperSitesWindowController.shared.show(url: page)
            phase = .idle
            message = "Link do \(site.name) otworzyłem w oknie „Tapety ze stron”: kliknij tam przycisk pobierania."
            return
        }
        guard Self.looksLikeLink(link) else {
            message = "To nie wygląda na link (https://…)."
            phase = .failed
            return
        }
        task?.cancel()
        phase = .probing
        message = nil
        info = nil
        thumbnail = nil
        stage = .checking
        task = Task { [weak self, importer] in
            do {
                let info = try await importer.probe(link)
                guard !Task.isCancelled else { return }
                self?.apply(info)
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error)
            }
        }
    }

    private func apply(_ info: RemoteVideoInfo) {
        Log.app.info("Import: \(info.title, privacy: .private) · \(info.duration.map(TimeCode.format) ?? "na żywo", privacy: .public)")
        self.info = info
        title = sourcePage?.title ?? info.title
        stage = nil
        phase = .ready
        if let duration = info.duration, !info.isLive {
            let start = min(max(0, requestedStart ?? 0), max(0, duration - 1))
            let end = duration <= 60 && start == 0 ? duration : min(duration, start + 30)
            fromText = TimeCode.format(start)
            toText = end >= duration ? Self.exact(duration) : TimeCode.format(end)
        }
        if let file {
            loadFileThumbnail(file, duration: info.duration ?? 0)
        } else {
            loadThumbnail(info)
        }
    }

    /// The full length, rounded down so it never exceeds the video.
    private static func exact(_ seconds: Double) -> String {
        TimeCode.format(floor(seconds))
    }

    /// Straight from the site first; if that fails (e.g. a firewall holds the
    /// app's connections), through yt-dlp.
    private func loadThumbnail(_ info: RemoteVideoInfo) {
        Task { [weak self, importer] in
            if let address = info.thumbnailURL, let url = URL(string: address) {
                var request = URLRequest(url: url)
                request.timeoutInterval = 4
                if let (data, _) = try? await URLSession.shared.data(for: request), let image = NSImage(data: data) {
                    if self?.info?.id == info.id { self?.thumbnail = image }
                    return
                }
            }
            do {
                let file = try await importer.fetchThumbnail(info)
                if self?.info?.id == info.id { self?.thumbnail = NSImage(contentsOf: file) }
            } catch {
                Log.app.error("Miniatura: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func startImport() {
        guard let info, phase == .ready || phase == .failed else { return }
        var options = ImportOptions()
        let whole = wholeFromNetwork && file == nil && !info.isLive
        if !info.isLive && !whole {
            guard let (start, end) = range else {
                message = rangeNote
                return
            }
            options.start = start
            options.end = end
        }
        options.fit = SceneFit(mode: fitMode, anchorX: anchorX, anchorY: anchorY)
        options.crossfade = smoothLoop ? 1.0 : 0
        options.removeBars = removeBars
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        options.title = name.isEmpty ? nil : name
        if file != nil { options.source = sourcePage }
        phase = .importing
        message = nil
        stage = info.isLive || whole ? .finishing : .downloading(nil)
        let cache = cacheStream
        let options2 = options
        let file = self.file
        task = Task { [weak self, importer] in
            do {
                let folder: URL
                if let file {
                    folder = try await importer.importFile(file, options: options2) { stage in
                        Task { @MainActor in
                            if self?.phase == .importing { self?.stage = stage }
                        }
                    }
                } else if info.isLive || whole {
                    folder = try await importer.addStream(info, fit: options2.fit, title: options2.title,
                                                          live: info.isLive, cache: cache)
                } else {
                    folder = try await importer.importVideo(info, options: options2) { stage in
                        Task { @MainActor in
                            if self?.phase == .importing { self?.stage = stage }
                        }
                    }
                }
                self?.finished(folder)
            } catch {
                if Task.isCancelled {
                    self?.phase = .ready
                    self?.stage = nil
                    self?.message = "Anulowano."
                } else {
                    self?.fail(error)
                }
            }
        }
    }

    private func finished(_ folder: URL) {
        phase = .done
        stage = nil
        // A video downloaded from a wallpaper site is now in the scene: its download folder can go.
        let downloads = Paths.downloads.standardizedFileURL.path
        if let folder = file?.standardizedFileURL.deletingLastPathComponent(),
           folder.deletingLastPathComponent().path == downloads {
            try? FileManager.default.removeItem(at: folder)
        }
        let id = folder.lastPathComponent
        Log.app.info("Import gotowy: \(id, privacy: .public)")
        engine?.reloadLibrary()
        if setAsWallpaper { engine?.setScene(id, preset: nil) }
        message = setAsWallpaper ? "Gotowe, scena jest już na pulpicie." : "Gotowe, scena jest w bibliotece."
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.phase == .done { self?.onClose?() }
        }
    }

    private func fail(_ error: Error) {
        phase = .failed
        stage = nil
        message = error.localizedDescription
        Log.app.error("Import: \(error.localizedDescription, privacy: .public)")
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// The browser bookmark that opens this window with the current page and time.
    nonisolated static let bookmarklet = """
    javascript:(()=>{const v=document.querySelector('video');const t=v?Math.floor(v.currentTime):0;location.href='scenka://import?url='+encodeURIComponent(location.href)+'&t='+t;})()
    """
}

struct ImportView: View {
    @ObservedObject var model: ImportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let file = model.file {
                HStack(spacing: 8) {
                    Image(systemName: model.sourceName == nil ? "film" : "arrow.down.circle").foregroundStyle(.secondary)
                    Text(file.lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let name = model.sourceName {
                        Text("z \(name)").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.sourceName == nil {
                        Button("Inny plik…") { model.chooseFile() }
                            .disabled(model.phase == .importing)
                        Button("Link zamiast pliku") { model.useLinkInstead() }
                            .disabled(model.phase == .importing)
                    }
                }
            } else {
                HStack {
                    TextField("Link do filmu (YouTube, Vimeo…)", text: $model.link)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.probe() }
                        .disabled(model.phase == .importing)
                    Button("Sprawdź") { model.probe() }
                        .disabled(model.busy || model.link.isEmpty)
                }
            }

            if model.phase == .probing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.file == nil ? "Sprawdzam link…" : "Czytam plik…").foregroundStyle(.secondary)
                }
            }

            if let info = model.info {
                details(info)
                Divider()
                fitSection
                Divider()
                options
            } else if model.phase != .probing {
                Text("Wklej link do filmu i naciśnij Sprawdź (albo upuść plik wideo na okno biblioteki). Wybierzesz fragment i dopasowanie do ekranu, a Scenka zrobi z niego płynną pętlę.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let message = model.message {
                Text(message)
                    .foregroundStyle(model.phase == .failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
            footer
        }
        .padding(18)
        .frame(width: 640)
        .frame(minHeight: 200)
    }

    private func details(_ info: RemoteVideoInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Tytuł").frame(width: 60, alignment: .leading)
                TextField("Tytuł sceny", text: $model.title).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 6) {
                if info.isLive {
                    Text("● NA ŻYWO").font(.caption.bold()).foregroundStyle(.red)
                }
                Text([info.uploader, info.duration.map(TimeCode.format),
                      info.width.flatMap { w in info.height.map { "\(w)×\($0)" } },
                      info.fps.map { "\(Int($0.rounded())) kl./s" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            if !info.isLive && model.file == nil {
                HStack(alignment: .firstTextBaseline) {
                    Text("Sposób").frame(width: 60, alignment: .leading)
                    Picker("Sposób", selection: $model.wholeFromNetwork) {
                        Text("Fragment w pętli").tag(false)
                        Text("Cały film z sieci").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .disabled(model.phase == .importing)
                }
            }
            if !info.isLive && !(model.wholeFromNetwork && model.file == nil) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Od").frame(width: 60, alignment: .leading)
                    TextField("0:00", text: $model.fromText).textFieldStyle(.roundedBorder).frame(width: 80)
                    Text("do")
                    TextField("0:30", text: $model.toText).textFieldStyle(.roundedBorder).frame(width: 80)
                    if let duration = model.duration {
                        Button("Cały film") {
                            model.fromText = "0:00"
                            model.toText = TimeCode.format(floor(duration))
                        }
                        .controlSize(.small)
                    }
                }
            }
            Text(model.rangeNote).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var fitSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dopasowanie do ekranu \(aspectText(model.screenAspect)) (film \(aspectText(model.videoAspect)))")
                .font(.headline)
            HStack(alignment: .top, spacing: 16) {
                fitChoice(.fill, label: "Wypełnij ekran, przytnij brzegi")
                fitChoice(.fitBlur, label: "Cały kadr na rozmytym tle")
            }
            if model.fitMode == .fill {
                if model.videoAspect < model.screenAspect - 0.01 {
                    HStack {
                        Text("Kadr: góra")
                        Slider(value: $model.anchorY, in: 0...1)
                        Text("dół")
                    }
                } else if model.videoAspect > model.screenAspect + 0.01 {
                    HStack {
                        Text("Kadr: lewo")
                        Slider(value: $model.anchorX, in: 0...1)
                        Text("prawo")
                    }
                }
            }
        }
    }

    private func fitChoice(_ mode: FitMode, label: String) -> some View {
        let selected = model.fitMode == mode
        return VStack(alignment: .leading, spacing: 6) {
            FitPreview(image: model.previewImage, videoAspect: model.videoAspect, screenAspect: model.screenAspect,
                       mode: mode, anchorX: model.anchorX, anchorY: model.anchorY)
                .frame(width: 290, height: 290 / model.screenAspect)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 3 : 1))
            HStack(spacing: 6) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(label)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.fitMode = mode }
        .disabled(model.phase == .importing)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.wholeFromNetwork && model.file == nil && !model.isLive {
                Toggle("Zapisuj film na dysku (kolejne pętle, praca bez sieci i ekran blokady)", isOn: $model.cacheStream)
            } else if !model.isLive {
                Toggle("Płynna pętla (koniec przechodzi w początek)", isOn: $model.smoothLoop)
                Toggle("Wytnij czarne pasy, jeśli są w filmie", isOn: $model.removeBars)
            }
            Toggle("Ustaw jako tapetę po dodaniu", isOn: $model.setAsWallpaper)
        }
        .disabled(model.phase == .importing)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.phase == .importing, let stage = model.stage {
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction = stage.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(stage.label).font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(model.showBookmarklet ? "Ukryj zakładkę" : "Z przeglądarki…") { model.showBookmarklet.toggle() }
                    .buttonStyle(.link)
                Spacer()
                if model.phase == .importing {
                    Button("Anuluj") { model.cancel() }
                } else {
                    Button("Zamknij") { model.onClose?() }
                        .keyboardShortcut(.cancelAction)
                }
                Button(model.isLive ? "Dodaj transmisję" : "Dodaj scenę") { model.startImport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.info == nil || model.busy || model.phase == .done
                              || (!model.isLive && !(model.wholeFromNetwork && model.file == nil) && model.range == nil))
            }
            if model.showBookmarklet {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Zakładka „Do Scenki”: dodaj w przeglądarce nową zakładkę i jako adres wklej skopiowany kod. Kliknięta podczas oglądania filmu otworzy to okno z linkiem i bieżącym momentem filmu jako początkiem.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Kopiuj kod zakładki") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ImportModel.bookmarklet, forType: .string)
                    }
                }
            }
        }
    }

    private func aspectText(_ aspect: Double) -> String {
        let known: [(Double, String)] = [(16.0 / 9, "16:9"), (16.0 / 10, "16:10"), (4.0 / 3, "4:3"), (21.0 / 9, "21:9"),
                                         (64.0 / 27, "21:9"), (2.0, "2:1"), (9.0 / 16, "9:16"), (1, "1:1"), (2.39, "2,39:1")]
        if let match = known.first(where: { abs($0.0 - aspect) < 0.03 }) { return match.1 }
        return String(format: "%.2f:1", aspect).replacingOccurrences(of: ".", with: ",")
    }
}

/// How the video's picture will sit on the screen, drawn from its thumbnail.
struct FitPreview: View {
    let image: NSImage?
    let videoAspect: Double
    let screenAspect: Double
    let mode: FitMode
    let anchorX: Double
    let anchorY: Double

    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width, H = geo.size.height
            ZStack(alignment: .topLeading) {
                Color.black
                if let image {
                    if mode == .fill {
                        let s = max(W / videoAspect, H)
                        let w = videoAspect * s, h = s
                        Image(nsImage: image).resizable()
                            .frame(width: w, height: h)
                            .offset(x: (W - w) * anchorX, y: (H - h) * anchorY)
                    } else {
                        let cover = max(W / videoAspect, H)
                        Image(nsImage: image).resizable()
                            .frame(width: videoAspect * cover, height: cover)
                            .offset(x: (W - videoAspect * cover) / 2, y: (H - cover) / 2)
                            .blur(radius: 10)
                            .brightness(-0.08)
                        let fit = min(W / videoAspect, H)
                        Image(nsImage: image).resizable()
                            .frame(width: videoAspect * fit, height: fit)
                            .offset(x: (W - videoAspect * fit) / 2, y: (H - fit) / 2)
                    }
                } else {
                    Text("podgląd").font(.caption).foregroundStyle(.secondary)
                        .frame(width: W, height: H)
                }
            }
            .frame(width: W, height: H, alignment: .topLeading)
            .clipped()
        }
    }
}

/// Finds black bars burnt into a thumbnail (letterbox or pillarbox), with the
/// importer's rule: only symmetric bars of at least 2% count.
enum ThumbnailBars {
    static func cropped(_ image: NSImage) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let rect = contentRect(cg), let part = cg.cropping(to: rect) else { return nil }
        return NSImage(cgImage: part, size: NSSize(width: part.width, height: part.height))
    }

    static func contentRect(_ image: CGImage) -> CGRect? {
        let w = min(320, image.width)
        let h = max(1, Int(Double(image.height) * Double(w) / Double(image.width)))
        var pixels = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func rowDark(_ y: Int) -> Bool {
            var sum = 0, peak: UInt8 = 0
            for x in 0..<w { let v = pixels[y * w + x]; sum += Int(v); peak = max(peak, v) }
            return peak < 48 && sum / w < 22
        }
        func columnDark(_ x: Int) -> Bool {
            var sum = 0, peak: UInt8 = 0
            for y in 0..<h { let v = pixels[y * w + x]; sum += Int(v); peak = max(peak, v) }
            return peak < 48 && sum / h < 22
        }
        var top = 0, bottom = 0, left = 0, right = 0
        while top < h / 3, rowDark(top) { top += 1 }
        while bottom < h / 3, rowDark(h - 1 - bottom) { bottom += 1 }
        while left < w / 3, columnDark(left) { left += 1 }
        while right < w / 3, columnDark(w - 1 - right) { right += 1 }
        func symmetric(_ a: Int, _ b: Int, _ size: Int) -> Int {
            let bar = min(a, b)
            guard bar >= Int(Double(size) * 0.02), abs(a - b) <= max(2, size / 50) else { return 0 }
            return bar
        }
        let vertical = symmetric(top, bottom, h), horizontal = symmetric(left, right, w)
        guard vertical > 0 || horizontal > 0 else { return nil }
        let sx = Double(image.width) / Double(w), sy = Double(image.height) / Double(h)
        return CGRect(x: Double(horizontal) * sx, y: Double(vertical) * sy,
                      width: Double(w - 2 * horizontal) * sx, height: Double(h - 2 * vertical) * sy).integral
    }
}
