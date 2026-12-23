import AppKit
import AVFoundation
import ScenkaCore
import SwiftUI

/// "Filmy z Pixabay": search Pixabay's free stock videos (the user's own API
/// key), preview on hover, click to download 4K (1080p when there is no 4K)
/// and finish in the import window (crop for 21:9, smooth loop).
@MainActor
final class PixabayWindowController: NSObject, NSWindowDelegate {
    static let shared = PixabayWindowController()

    private var window: NSWindow?
    private var model: PixabayModel?

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        FileDownload.cleanOld()
        let model = PixabayModel()
        model.search()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Filmy z Pixabay"
        window.contentMinSize = NSSize(width: 820, height: 560)
        window.contentView = NSHostingView(rootView: PixabayView(model: model))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        self.model = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model?.close()
        window = nil
        model = nil
    }

    // MARK: Test aids (scenka://pixabay-test, debug switch only)

    func logState() {
        guard let model else {
            Log.app.info("Pixabay: okno zamknięte")
            return
        }
        Log.app.info("Pixabay: klucz \(model.hasKey ? "jest" : "brak", privacy: .public) · filmów \(model.videos.count, privacy: .public) z \(model.totalHits, privacy: .public) · miniatur \(model.thumbnails.count, privacy: .public) · pobieranie \(model.transfer.map { "\($0.id) \($0.bytes) B" } ?? "-", privacy: .public) · uwaga: \(model.message ?? "-", privacy: .public)")
        for video in model.videos.prefix(3) {
            Log.app.info("Pixabay: \(video.id, privacy: .public) „\(video.title, privacy: .public)” \(video.best.map { "\($0.width)×\($0.height) \($0.size) B" } ?? "-", privacy: .public)")
        }
    }

    func writeSnapshot() {
        guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: Paths.snapshots.appendingPathComponent("pixabay-window.png"))
    }

    func testSearch(_ text: String) {
        show()
        model?.text = text
        model?.search()
    }

    func testPick(_ index: Int) {
        guard let model, model.videos.indices.contains(index) else { return }
        model.pick(model.videos[index])
    }
}

@MainActor
final class PixabayModel: ObservableObject {
    struct Transfer {
        var id: Int
        var bytes: Int64 = 0
        var total: Int64?
        var fraction: Double? {
            guard let total, total > 0 else { return nil }
            return min(1, Double(bytes) / Double(total))
        }
    }

    @Published private(set) var hasKey = PixabayModel.key != nil
    @Published var keyDraft = ""
    /// Pixabay refused the saved key.
    @Published private(set) var keyRejected = false
    @Published var text = ""
    @Published var category = Pixabay.Category.all {
        didSet { if category != oldValue { search() } }
    }
    @Published var order = Pixabay.Order.popular {
        didSet { if order != oldValue { search() } }
    }
    @Published private(set) var videos: [Pixabay.Video] = []
    @Published private(set) var totalHits = 0
    @Published private(set) var loading = false
    @Published private(set) var message: String?
    @Published private(set) var thumbnails: [Int: NSImage] = [:]
    @Published var hovered: Int?
    @Published private(set) var transfer: Transfer?
    @Published private(set) var shown = Pixabay.Query()

    private var page = 1
    private var searchTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var loadingThumbnails: Set<Int> = []
    private var keyObserver: NSObjectProtocol?
    private static let session = URLSession(configuration: .ephemeral)

    static var key: String? {
        Keychain.read(Keychain.pixabayAccount).flatMap { $0.isEmpty ? nil : $0 }
    }

    init() {
        keyObserver = NotificationCenter.default.addObserver(forName: Keychain.changed, object: nil, queue: .main) { [weak self] note in
            guard (note.object as? String) == Keychain.pixabayAccount else { return }
            MainActor.assumeIsolated { self?.keyChanged() }
        }
    }

    /// Pixabay returns at most 500 videos for one question.
    var canLoadMore: Bool { !loading && !videos.isEmpty && videos.count < min(totalHits, 500) }

    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Pixabay.isPlausibleKey(key) else {
            message = "To nie wygląda na klucz Pixabay (litery, cyfry i myślniki)."
            return
        }
        keyDraft = ""
        Keychain.write(Keychain.pixabayAccount, key)
    }

    func removeKey() {
        Keychain.write(Keychain.pixabayAccount, nil)
    }

    private func keyChanged() {
        hasKey = Self.key != nil
        keyRejected = false
        message = nil
        videos = []
        totalHits = 0
        if hasKey { search() }
    }

    func search() {
        page = 1
        load(reset: true)
    }

    func loadMore() {
        guard canLoadMore else { return }
        page += 1
        load(reset: false)
    }

    private func load(reset: Bool) {
        guard let key = Self.key else {
            hasKey = false
            return
        }
        searchTask?.cancel()
        let query = Pixabay.Query(text: text, category: category, order: order, page: page)
        loading = true
        message = nil
        if reset {
            videos = []
            totalHits = 0
            shown = query
        }
        searchTask = Task { [weak self] in
            do {
                let result = try await Pixabay.search(query, key: key)
                guard !Task.isCancelled, let self else { return }
                let known = Set(self.videos.map(\.id))
                self.videos += result.hits.filter { !known.contains($0.id) && $0.best != nil }
                self.totalHits = result.totalHits
                self.loading = false
                if self.videos.isEmpty { self.message = "Nic nie znaleziono. Spróbuj innych słów albo innej kategorii." }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.loading = false
                if !reset { self.page -= 1 }
                if case Pixabay.Failure.invalidKey = error { self.keyRejected = true }
                self.message = error.localizedDescription
                Log.app.error("Pixabay: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func loadThumbnail(_ video: Pixabay.Video) {
        guard thumbnails[video.id] == nil, !loadingThumbnails.contains(video.id), let url = video.thumbnailURL else { return }
        loadingThumbnails.insert(video.id)
        Task { [weak self] in
            let data = try? await Self.session.data(from: url).0
            guard let self else { return }
            self.loadingThumbnails.remove(video.id)
            if let data, let image = NSImage(data: data) { self.thumbnails[video.id] = image }
        }
    }

    /// Downloads the video, then the import window takes over.
    func pick(_ video: Pixabay.Video) {
        guard transfer == nil else {
            message = "Poczekaj, aż skończy się pobieranie."
            return
        }
        let expected = video.best?.size ?? 0
        transfer = Transfer(id: video.id, total: expected > 0 ? expected : nil)
        message = nil
        Log.app.info("Pixabay: pobieranie \(video.id, privacy: .public) (\(video.best.map { "\($0.width)×\($0.height)" } ?? "-", privacy: .public))")
        downloadTask = Task { [weak self] in
            do {
                let file = try await Pixabay.download(video) { done, total in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.transfer?.id == video.id else { return }
                            self.transfer?.bytes = done
                            if let total { self.transfer?.total = total }
                        }
                    }
                }
                guard let self else { return }
                self.transfer = nil
                Log.app.info("Pixabay: pobrano \(video.id, privacy: .public)")
                ImportWindowController.shared.show(file: file, source: video.source)
            } catch {
                guard let self else { return }
                if self.transfer?.id == video.id { self.transfer = nil }
                if error is CancellationError || (error as NSError).code == NSURLErrorCancelled { return }
                self.message = "Pobieranie nie powiodło się: \(error.localizedDescription)"
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        transfer = nil
    }

    func close() {
        searchTask?.cancel()
        cancelDownload()
        hovered = nil
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
    }
}

struct PixabayView: View {
    @ObservedObject var model: PixabayModel

    var body: some View {
        VStack(spacing: 0) {
            if model.hasKey {
                searchBar
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                Divider()
                results
            } else {
                keyForm
            }
            Divider()
            footer
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            TextField("Szukaj filmów, np. morze, las, deszcz, kosmos", text: $model.text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.search() }
            Picker("Kategoria", selection: $model.category) {
                ForEach(Pixabay.Category.allCases) { category in Text(category.title).tag(category) }
            }
            .fixedSize()
            Picker("Kolejność", selection: $model.order) {
                ForEach(Pixabay.Order.allCases, id: \.self) { order in Text(order.title).tag(order) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("Szukaj") { model.search() }
        }
    }

    private var heading: String {
        if model.shown.isEditorsChoice { return "Wybór redakcji Pixabay" }
        let words = model.shown.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let what = words.isEmpty ? model.shown.category.title : "„\(words)”"
        return "\(what): \(model.totalHits) filmów"
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !model.videos.isEmpty || !model.loading {
                    Text(heading).font(.headline)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 420), spacing: 14)], spacing: 18) {
                    ForEach(model.videos) { video in card(video) }
                }
                if model.loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
                } else if model.canLoadMore {
                    Button("Więcej filmów") { model.loadMore() }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .padding(14)
        }
    }

    private func card(_ video: Pixabay.Video) -> some View {
        let transfer = model.transfer?.id == video.id ? model.transfer : nil
        return VStack(alignment: .leading, spacing: 5) {
            Color.black.opacity(0.2)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let image = model.thumbnails[video.id] {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    }
                }
                .overlay {
                    if model.hovered == video.id, transfer == nil, let preview = video.preview,
                       let url = URL(string: preview.url), Pixabay.isPixabayURL(url) {
                        PreviewPlayer(url: url)
                    }
                }
                .overlay {
                    if let transfer {
                        ZStack {
                            Color.black.opacity(0.6)
                            VStack(spacing: 8) {
                                if let fraction = transfer.fraction {
                                    ProgressView(value: fraction).frame(width: 160)
                                    Text("Pobieranie \(Int(fraction * 100))%").foregroundStyle(.white)
                                } else {
                                    ProgressView().controlSize(.small)
                                    Text("Pobieranie…").foregroundStyle(.white)
                                }
                            }
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 4) {
                        badge(Self.duration(video.duration))
                        badge((video.best?.width ?? 0) >= 3840 ? "4K" : "HD")
                    }
                    .padding(6)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside {
                        model.hovered = video.id
                    } else if model.hovered == video.id {
                        model.hovered = nil
                    }
                }
                .onTapGesture { model.pick(video) }
                .onAppear { model.loadThumbnail(video) }
                .help("Kliknij, żeby pobrać film i dodać go do Scenki")
            Text(video.title).lineLimit(1)
            Text(video.user.map { "autor: \($0)" } ?? "Pixabay")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
    }

    private static func duration(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var keyForm: some View {
        VStack(spacing: 14) {
            Image(systemName: "key").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Filmy z Pixabay potrzebują Twojego darmowego klucza API").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Zaloguj się na pixabay.com.")
                Text("2. Otwórz pixabay.com/api/docs: klucz jest przy parametrze „key”.")
                Text("3. Wklej go tutaj. Trafi do pęku kluczy macOS, a do Pixabay tylko przy wyszukiwaniu.")
            }
            .foregroundStyle(.secondary)
            Button("Otwórz pixabay.com/api/docs") { NSWorkspace.shared.open(Pixabay.keyPage) }
            HStack {
                SecureField("Klucz API", text: $model.keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 380)
                    .onSubmit { model.saveKey() }
                Button("Zapisz") { model.saveKey() }
                    .disabled(model.keyDraft.isEmpty)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 10) {
            if let transfer = model.transfer {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                if let fraction = transfer.fraction {
                    Text("Pobieranie filmu: \(Self.size(transfer.bytes)) z \(Self.size(transfer.total ?? 0)) (\(Int(fraction * 100))%)")
                        .monospacedDigit()
                } else {
                    Text("Pobieranie filmu: \(Self.size(transfer.bytes))").monospacedDigit()
                }
                Button("Anuluj") { model.cancelDownload() }
            } else if let message = model.message {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(message).lineLimit(2)
                if model.keyRejected {
                    Button("Zmień klucz") { model.removeKey() }
                }
            } else {
                Text("Filmy z Pixabay na licencji Pixabay: za darmo, bez obowiązku podawania autora. Kliknij film, żeby go pobrać.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Link("pixabay.com", destination: Pixabay.home)
        }
        .font(.callout)
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// A muted, looping preview of a small Pixabay version, shown on hover.
private struct PreviewPlayer: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PreviewPlayerView { PreviewPlayerView(url: url) }
    func updateNSView(_ nsView: PreviewPlayerView, context: Context) {}
    static func dismantleNSView(_ nsView: PreviewPlayerView, coordinator: ()) { nsView.stop() }
}

private final class PreviewPlayerView: NSView {
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?

    init(url: URL) {
        super.init(frame: .zero)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        self.layer = layer
        wantsLayer = true
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        player.play()
    }

    required init?(coder: NSCoder) { nil }

    /// Clicks and hovering belong to the card underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func stop() {
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
    }
}
