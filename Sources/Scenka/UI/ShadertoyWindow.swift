import AppKit
import ScenkaCore
import SwiftUI

/// "Dodaj shader ze Shadertoy…": a link (through the official API, with the
/// user's own key) or pasted code, a live preview, then a scene in the library.
@MainActor
final class ShadertoyWindowController: NSObject, NSWindowDelegate {
    static let shared = ShadertoyWindowController()

    weak var engine: WallpaperEngine?
    private var window: NSWindow?
    private var model: ShadertoyModel?

    /// `fetch`: start downloading right away (not for `scenka://` links: a web page
    /// may open those, so there the user clicks "Pobierz").
    func show(link: String? = nil, fetch: Bool = true) {
        if let window, let model {
            if let link { model.prefill(link, fetch: fetch) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = ShadertoyModel(engine: engine)
        model.onClose = { [weak self] in self?.window?.close() }
        if let link {
            model.prefill(link, fetch: fetch)
        } else {
            Task { @MainActor [weak model] in
                guard let copied = await ImportWindowController.linkOnClipboard(), let model, model.link.isEmpty,
                      Shadertoy.shaderID(from: copied) != nil else { return }
                model.prefill(copied)
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Dodaj shader ze Shadertoy"
        window.contentMinSize = NSSize(width: 560, height: 560)
        window.contentView = NSHostingView(rootView: ShadertoyView(model: model))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        self.model = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model?.discard()
        window = nil
        model = nil
    }

    /// Test aid: the window as a PNG in Cache/Snapshots.
    func writeSnapshot() {
        guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: Paths.snapshots.appendingPathComponent("shadertoy-window.png"))
    }

    /// Test aid: preview pasted code (as if typed in the window).
    func testCode(_ code: String, name: String) {
        show()
        model?.mode = .code
        model?.code = code
        model?.name = name
        model?.previewCode()
    }

    /// Test aid: an API answer read from a file, previewed like a fetched shader (no textures).
    func testAPI(_ data: Data) {
        show()
        model?.previewAPI(data)
    }

    /// Test aid: "Dodaj do Scenki", as if clicked.
    func testAdd(setAsWallpaper: Bool) {
        model?.setAsWallpaper = setAsWallpaper
        model?.add()
    }

    /// Test aid: the current state in the log.
    func logState() {
        guard let model else { return }
        Log.app.info("Shadertoy: stan \(String(describing: model.phase), privacy: .public), błędy: \(model.errors.count, privacy: .public) \(model.errors.first ?? "", privacy: .public)")
    }
}

@MainActor
final class ShadertoyModel: ObservableObject {
    enum Mode: String { case link, code }
    enum Phase: Equatable {
        case idle, fetching, preview, adding, added(String), failed(String)
    }

    private weak var engine: WallpaperEngine?
    var onClose: (() -> Void)?

    @Published var mode: Mode = .link
    @Published var link = ""
    @Published var code = ""
    @Published var name = ""
    @Published var setAsWallpaper = true
    @Published var keyDraft = ""
    @Published private(set) var hasKey = Keychain.read(Keychain.shadertoyAccount)?.isEmpty == false
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var errors: [String] = []
    @Published private(set) var notes: [String] = []
    @Published private(set) var title = ""
    @Published private(set) var credit = ""
    @Published private(set) var previewView: NSView?

    private var staging: URL?
    private var renderer: WebSceneRenderer?
    private var fetchTask: Task<Void, Never>?

    init(engine: WallpaperEngine?) {
        self.engine = engine
    }

    func prefill(_ link: String, fetch shouldFetch: Bool = true) {
        self.link = link
        mode = .link
        if hasKey && shouldFetch { fetch() }
    }

    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Keychain.write(Keychain.shadertoyAccount, key)
        keyDraft = ""
        hasKey = true
        if !link.isEmpty { fetch() }
    }

    // MARK: Fetching and preview

    func fetch() {
        guard let id = Shadertoy.shaderID(from: link) else {
            phase = .failed(Shadertoy.Failure.notAShaderLink.description)
            return
        }
        guard let key = Keychain.read(Keychain.shadertoyAccount), !key.isEmpty else {
            hasKey = false
            phase = .failed(Shadertoy.Failure.noKey.description)
            return
        }
        fetchTask?.cancel()
        phase = .fetching
        errors = []
        notes = []
        fetchTask = Task { [weak self] in
            do {
                let fetched = try await Shadertoy.fetch(id: id, key: key)
                var textures: [(file: String, data: Data)] = []
                for texture in fetched.textures {
                    let (data, _) = try await URLSession.shared.data(from: texture.url)
                    textures.append((texture.file, data))
                }
                var thumbnail: Data?
                if let url = fetched.thumbnail { thumbnail = try? await URLSession.shared.data(from: url).0 }
                guard let self, !Task.isCancelled else { return }
                var notes: [String] = []
                if !fetched.unsupported.isEmpty {
                    notes.append("Bez obsługi (czarne): " + fetched.unsupported.joined(separator: ", "))
                }
                self.notes = notes
                self.showPreview(fetched.document, textures: textures, thumbnail: thumbnail)
            } catch let failure as Shadertoy.Failure {
                guard let self else { return }
                self.phase = .failed(failure.description)
                if case .api(let message) = failure, message.lowercased().contains("not found") {
                    self.mode = .code   // the author did not allow the API: paste the code instead
                }
            } catch {
                self?.phase = .failed("Shadertoy: \(error.localizedDescription)")
            }
        }
    }

    func previewAPI(_ data: Data) {
        do {
            let fetched = try Shadertoy.parse(api: data)
            errors = []
            notes = fetched.unsupported.isEmpty ? [] : ["Bez obsługi (czarne): " + fetched.unsupported.joined(separator: ", ")]
            showPreview(fetched.document, textures: [], thumbnail: nil)
        } catch {
            phase = .failed(String(describing: error))
        }
    }

    func previewCode() {
        do {
            let document = try Shadertoy.document(code: code, name: name, link: link.isEmpty ? nil : link)
            errors = []
            notes = []
            showPreview(document, textures: [], thumbnail: nil)
        } catch {
            phase = .failed(String(describing: error))
        }
    }

    private func showPreview(_ document: Shadertoy.Document, textures: [(file: String, data: Data)], thumbnail: Data?) {
        stopPreview()
        let folder = Shadertoy.stagingFolder()
        do {
            try Shadertoy.write(document, textures: textures, thumbnail: thumbnail, to: folder)
            let manifest = try JSONDecoder().decode(SceneManifest.self, from: Data(contentsOf: folder.appendingPathComponent("scene.json")))
            let renderer = try WebSceneRenderer(pkg: ScenePackage(manifest: manifest, folder: folder, isBundled: false), values: [:])
            renderer.onPageError = { [weak self] text in
                DispatchQueue.main.async { self?.errors.append(text) }
            }
            renderer.start()
            self.renderer = renderer
            self.staging = folder
            previewView = renderer.view
            title = document.name
            credit = [document.author.map { "autor: \($0)" }, document.license ?? "licencja: CC BY-NC-SA 3.0 (domyślna Shadertoy)"]
                .compactMap { $0 }.joined(separator: " · ")
            if name.isEmpty || mode == .link { name = document.name }
            phase = .preview
        } catch {
            try? FileManager.default.removeItem(at: folder)
            phase = .failed("Nie da się przygotować podglądu: \(error.localizedDescription)")
        }
    }

    private func stopPreview() {
        renderer?.stop()
        renderer = nil
        previewView = nil
        if let staging { try? FileManager.default.removeItem(at: staging) }
        staging = nil
    }

    // MARK: Adding

    func add() {
        guard phase == .preview, let staging else { return }
        phase = .adding
        // A name typed for pasted code goes into the scene.
        if mode == .code, !name.isEmpty { rename(staging, to: name) }
        renderer?.stop()
        renderer = nil
        previewView = nil
        do {
            let id = try Shadertoy.install(folder: staging)
            self.staging = nil
            engine?.reloadLibrary()
            if setAsWallpaper { engine?.setScene(id, preset: nil) }
            Log.app.info("Shadertoy: dodano \(id, privacy: .public)")
            phase = .added(id)
        } catch {
            phase = .failed("Nie da się dodać sceny: \(error.localizedDescription)")
        }
    }

    private func rename(_ folder: URL, to name: String) {
        try? Shadertoy.setTitle(name, in: folder)
    }

    func discard() {
        fetchTask?.cancel()
        stopPreview()
    }
}

/// The preview: the scene's own view, hosted in SwiftUI.
private struct PreviewHost: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.cgColor
        view.frame = box.bounds
        view.autoresizingMask = [.width, .height]
        box.addSubview(view)
        return box
    }
    func updateNSView(_ box: NSView, context: Context) {
        if view.superview !== box {
            box.subviews.forEach { $0.removeFromSuperview() }
            view.frame = box.bounds
            view.autoresizingMask = [.width, .height]
            box.addSubview(view)
        }
    }
}

struct ShadertoyView: View {
    @ObservedObject var model: ShadertoyModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $model.mode) {
                Text("Link").tag(ShadertoyModel.Mode.link)
                Text("Wklejony kod").tag(ShadertoyModel.Mode.code)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if model.mode == .link {
                linkSection
            } else {
                codeSection
            }

            previewSection

            Spacer(minLength: 0)
            footer
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 560)
    }

    private var linkSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("https://www.shadertoy.com/view/…", text: $model.link)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.fetch() }
                Button("Pobierz") { model.fetch() }
                    .disabled(model.link.isEmpty || model.phase == .fetching || !model.hasKey)
            }
            if !model.hasKey {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Shadertoy wydaje shadery aplikacjom tylko z kluczem API. Klucz jest darmowy: zaloguj się na shadertoy.com, otwórz „Your Apps” i utwórz aplikację. Scenka trzyma klucz w pęku kluczy macOS.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        SecureField("Klucz API Shadertoy", text: $model.keyDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { model.saveKey() }
                        Button("Zapisz klucz") { model.saveKey() }.disabled(model.keyDraft.isEmpty)
                        Link("Twoje aplikacje…", destination: URL(string: "https://www.shadertoy.com/myapps")!)
                    }
                }
            }
            Text("Przez API działają shadery, które autor opublikował jako „Public + API”. Inne skopiuj z zakładki Image i wklej w „Wklejony kod”.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var codeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Nazwa", text: $model.name).textFieldStyle(.roundedBorder)
                TextField("Link do strony shadera (opcjonalnie, do podpisu)", text: $model.link).textFieldStyle(.roundedBorder)
            }
            TextEditor(text: $model.code)
                .font(.system(size: 11, design: .monospaced))
                .frame(minHeight: 140, maxHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack {
                Text("Kod z zakładki Image (z funkcją mainImage). Shadery z buforami lub teksturami działają tylko z linku przez API.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Podgląd") { model.previewCode() }.disabled(model.code.isEmpty)
            }
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color.black)
            if let view = model.previewView {
                PreviewHost(view: view).clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                switch model.phase {
                case .fetching: ProgressView("Pobieram shader…")
                case .added: Label("Dodano do biblioteki (Shadery)", systemImage: "checkmark.circle").foregroundStyle(.white)
                default: Text("Tu pojawi się podgląd").foregroundStyle(.white.opacity(0.4))
                }
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)

        if model.phase == .preview || !model.errors.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if !model.title.isEmpty { Text(model.title).font(.headline) }
                if !model.credit.isEmpty { Text(model.credit).font(.caption).foregroundStyle(.secondary) }
                ForEach(model.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                ForEach(model.errors.prefix(4), id: \.self) { error in
                    Text(error).font(.system(size: 10, design: .monospaced)).foregroundStyle(.red)
                        .lineLimit(4).textSelection(.enabled)
                }
            }
        }
        if case .failed(let message) = model.phase {
            Text(message).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Ustaw jako tapetę", isOn: $model.setAsWallpaper)
            Spacer()
            if case .added = model.phase {
                Button("Zamknij") { model.onClose?() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Anuluj") { model.onClose?() }.keyboardShortcut(.cancelAction)
                Button("Dodaj do Scenki") { model.add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.phase != .preview || !model.errors.isEmpty)
            }
        }
    }
}
