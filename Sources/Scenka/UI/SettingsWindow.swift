import AppKit
import ScenkaCore
import ServiceManagement
import SwiftUI

/// "Ustawienia…" (⌘,): every switch of the menu bar menu in one window,
/// with plain on/off toggles.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    weak var engine: WallpaperEngine?
    private var window: NSWindow?
    private var model: SettingsModel?

    func show() {
        if let window, let model {
            model.reload()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let engine else { return }
        let model = SettingsModel(engine: engine)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Ustawienia Scenki"
        window.contentMinSize = NSSize(width: 480, height: 420)
        window.contentView = NSHostingView(rootView: SettingsView(model: model))
        window.isReleasedWhenClosed = false
        window.delegate = self
        if !window.setFrameUsingName("ScenkaSettings") { window.center() }
        window.setFrameAutosaveName("ScenkaSettings")
        self.window = window
        self.model = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        model = nil
    }

    /// Test aid: the window as a PNG in Cache/Snapshots.
    func writeSnapshot() {
        guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: Paths.snapshots.appendingPathComponent("settings-window.png"))
        Log.app.info("Migawka ustawień: \(Int(view.bounds.width), privacy: .public)×\(Int(view.bounds.height), privacy: .public)")
    }
}

/// What the window shows, read again whenever the engine, the weather, the
/// recordings or the network copies change.
@MainActor
final class SettingsModel: ObservableObject {
    private let engine: WallpaperEngine
    private var tokens: [NSObjectProtocol] = []

    @Published private(set) var config: AppConfig
    @Published private(set) var weatherStatus = ""
    @Published private(set) var weatherDenied = false
    @Published private(set) var recordedAnimations = 0
    @Published private(set) var allAnimations = 0
    @Published private(set) var recording = false
    @Published private(set) var cacheBytes: Int64 = 0
    @Published private(set) var opensAtLogin = false
    /// The scenes on screen now, whose effects the window edits.
    @Published private(set) var effectTargets: [EffectTarget] = []
    /// Other scenes with effects of their own.
    @Published private(set) var otherEffects: [EffectTarget] = []

    struct EffectTarget: Identifiable, Hashable {
        let id: String   // WallpaperEngine.effectsKey
        let title: String
    }

    init(engine: WallpaperEngine) {
        self.engine = engine
        self.config = engine.config
        let center = NotificationCenter.default
        for name in [WallpaperEngine.stateDidChange, WeatherService.changed, SceneBaker.changed, StreamCache.changed, Keychain.changed] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            })
        }
        reload()
    }

    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }

    func reload() {
        config = engine.config
        hasShadertoyKey = Keychain.read(Keychain.shadertoyAccount)?.isEmpty == false
        hasPixabayKey = Keychain.read(Keychain.pixabayAccount)?.isEmpty == false
        let weather = WeatherService.shared
        weatherStatus = weather.menuStatus
        weatherDenied = weather.state == .denied
        let baker = SceneBaker.shared
        let states = baker.allJobs().map { baker.state($0) }
        allAnimations = states.count
        recordedAnimations = states.filter { $0 == .ready }.count
        recording = states.contains { state in
            if case .recording = state { return true }
            return state == .queued
        }
        cacheBytes = StreamCache.shared.totalBytes
        opensAtLogin = SMAppService.mainApp.status == .enabled
        effectTargets = engine.effectTargets.map { EffectTarget(id: $0.key, title: $0.title) }
        let onScreen = Set(effectTargets.map(\.id))
        otherEffects = config.effects.keys.filter { !onScreen.contains($0) }
            .map { EffectTarget(id: $0, title: engine.effectsTitle($0)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func effects(_ key: String) -> SceneEffects {
        config.effects[key] ?? SceneEffects()
    }

    /// A slider: the desktop follows while dragging, the value is saved when it is let go.
    func effect(_ key: String, _ field: WritableKeyPath<SceneEffects, Double>) -> Binding<Double> {
        Binding(get: { self.effects(key)[keyPath: field] },
                set: { value in
                    var effects = self.effects(key)
                    effects[keyPath: field] = value
                    self.config.effects[key] = effects
                    self.engine.setEffects(key, save: false) { $0[keyPath: field] = value }
                })
    }

    func saveEffects(_ key: String) {
        engine.setEffects(key) { _ in }
        reload()
    }

    func clearEffects(_ key: String) {
        engine.setEffects(key) { $0 = SceneEffects() }
        reload()
    }

    // MARK: Changes (the same engine calls as the menu)

    func overlay<Value>(_ key: WritableKeyPath<OverlaySettings, Value>) -> Binding<Value> {
        Binding(get: { self.config.overlay[keyPath: key] },
                set: { value in
                    self.engine.setOverlay { $0[keyPath: key] = value }
                    self.reload()
                })
    }

    func energy(_ key: WritableKeyPath<EnergySettings, Bool>) -> Binding<Bool> {
        Binding(get: { self.config.energy[keyPath: key] },
                set: { value in
                    self.engine.updateEnergy { $0[keyPath: key] = value }
                    self.reload()
                })
    }

    var smoothFPS: Binding<Int> {
        Binding(get: { self.config.smoothFPS },
                set: { self.engine.setSmoothFPS($0); self.reload() })
    }

    var cursorInteraction: Binding<Bool> {
        Binding(get: { self.config.cursorInteraction },
                set: { self.engine.setCursorInteraction($0); self.reload() })
    }

    var recordFromDesktop: Binding<Bool> {
        Binding(get: { self.config.recordForLockScreen },
                set: { self.engine.setRecordForLockScreen($0); self.reload() })
    }

    var streamCacheGB: Binding<Double> {
        Binding(get: { self.config.streamCacheGB },
                set: { self.engine.setStreamCacheGB($0); self.reload() })
    }

    var loginItem: Binding<Bool> {
        Binding(get: { self.opensAtLogin },
                set: { on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {
                        Log.app.error("Logowanie: \(String(describing: error), privacy: .public)")
                    }
                    self.reload()
                })
    }

    @Published var shadertoyKeyDraft = ""
    @Published private(set) var hasShadertoyKey = Keychain.read(Keychain.shadertoyAccount)?.isEmpty == false

    func saveShadertoyKey() {
        let key = shadertoyKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Keychain.write(Keychain.shadertoyAccount, key)
        shadertoyKeyDraft = ""
        hasShadertoyKey = true
    }

    func removeShadertoyKey() {
        Keychain.write(Keychain.shadertoyAccount, nil)
        hasShadertoyKey = false
    }

    @Published var pixabayKeyDraft = ""
    @Published private(set) var hasPixabayKey = Keychain.read(Keychain.pixabayAccount)?.isEmpty == false
    @Published private(set) var pixabayKeyNote: String?

    func savePixabayKey() {
        let key = pixabayKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Pixabay.isPlausibleKey(key) else {
            pixabayKeyNote = "To nie wygląda na klucz Pixabay (litery, cyfry i myślniki)."
            return
        }
        pixabayKeyNote = nil
        pixabayKeyDraft = ""
        Keychain.write(Keychain.pixabayAccount, key)
        hasPixabayKey = true
    }

    func removePixabayKey() {
        Keychain.write(Keychain.pixabayAccount, nil)
        hasPixabayKey = false
    }

    func recordAll() {
        SceneBaker.shared.recordAll()
        reload()
    }
}

/// A section's note under its box: small, grey, from the left edge.
private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    private let positions: [(OverlaySettings.Position, String)] = [
        (.bottomLeft, "Lewy dolny róg"), (.topLeft, "Lewy górny róg"), (.topCenter, "Środek u góry"),
        (.topRight, "Prawy górny róg"), (.bottomRight, "Prawy dolny róg"),
    ]
    private let styles: [(OverlaySettings.Style, String)] = [
        (.scene, "Według sceny"), (.matrix, "Jak w Matrixie"), (.system, "Systemowy"),
    ]

    var body: some View {
        Form {
            Section {
                Toggle("Zegar i data", isOn: model.overlay(\.clock))
                Toggle("Pogoda", isOn: model.overlay(\.weather))
                if model.config.overlay.weather {
                    LabeledContent("Teraz", value: model.weatherStatus)
                    if model.weatherDenied {
                        Button("Włącz lokalizację dla Scenki…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                Picker("Położenie", selection: model.overlay(\.position)) {
                    ForEach(positions, id: \.0) { Text($0.1).tag($0.0) }
                }
                Picker("Styl", selection: model.overlay(\.style)) {
                    ForEach(styles, id: \.0) { Text($0.1).tag($0.0) }
                }
            } header: {
                Text("Nakładki na tapecie")
            } footer: {
                Note("„Według sceny”: na Matrixie w jego kolorze, na filmach jak zegar na ekranie blokady. Pogoda z Open-Meteo; do sieci trafia położenie zaokrąglone do ok. 1 km.")
            }

            Section {
                if model.effectTargets.isEmpty {
                    Text("Na pulpicie nie ma teraz żadnej sceny.").foregroundStyle(.secondary)
                }
                ForEach(model.effectTargets) { target in
                    effectRows(target)
                }
                if !model.otherEffects.isEmpty {
                    DisclosureGroup("Inne sceny z efektami (\(model.otherEffects.count))") {
                        ForEach(model.otherEffects) { target in
                            LabeledContent(target.title) {
                                HStack {
                                    Text(summary(model.effects(target.id))).foregroundStyle(.secondary)
                                    Button("Usuń") { model.clearEffects(target.id) }
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Efekty obrazu")
            } footer: {
                Note("Każda scena ma własne efekty; tu ustawiasz scenę, która jest teraz na pulpicie. Działają tylko na pulpicie: ekran blokady i wygaszacz pokazują czysty obraz. Rozmycie zużywa trochę więcej energii.")
            }

            Section {
                Toggle("Reagują na kursor", isOn: model.cursorInteraction)
            } header: {
                Text("Animacje")
            } footer: {
                Note("Matrix (Metal) rozstępuje się i budzi wokół kursora, a Soft Motion niesie za nim trzecie światło. Działa tylko nad gołym pulpitem; nad oknami, Dockiem albo po kilku sekundach bez ruchu efekt łagodnie znika. Scenka czyta tylko położenie kursora, bez kliknięć i klawiszy.")
            }

            Section {
                Toggle("Wstrzymuj, gdy pulpit jest zasłonięty", isOn: model.energy(\.pauseWhenHidden))
                Toggle("Wstrzymuj na baterii", isOn: model.energy(\.pauseOnBattery))
                Toggle("Wstrzymuj w trybie niskiego zużycia energii", isOn: model.energy(\.pauseOnLowPower))
                Toggle("Wstrzymuj przy wysokiej temperaturze", isOn: model.energy(\.pauseOnThermalPressure))
                Toggle("30 kl./s na baterii", isOn: model.energy(\.reduceFPSOnBattery))
                Toggle("Graj przy zablokowanym ekranie (pulpit zdalny)", isOn: model.energy(\.playWhenLocked))
                Picker("Płynność animacji", selection: model.smoothFPS) {
                    Text("30 kl./s").tag(30)
                    Text("60 kl./s").tag(60)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Energia")
            }

            Section {
                Toggle("Nagrywaj animację z pulpitu (ok. 50 MB na preset)", isOn: model.recordFromDesktop)
                LabeledContent("Nagrane animacje") {
                    HStack {
                        Text(model.recording ? "\(model.recordedAnimations) z \(model.allAnimations), nagrywam…"
                                             : "\(model.recordedAnimations) z \(model.allAnimations)")
                        if model.recordedAnimations < model.allAnimations && !model.recording {
                            Button("Nagraj wszystkie") { model.recordAll() }
                        }
                    }
                }
                Button("Otwórz Ustawienia › Tapeta…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            } header: {
                Text("Ekran blokady i wygaszacz")
            } footer: {
                Note("W Ustawieniach systemowych wybierz w sekcji „Scenka” pozycję „Jak na pulpicie” albo dowolną nagraną animację lub film.")
            }

            Section {
                LabeledContent("Miejsce na kopie") {
                    Stepper("\(Int(model.config.streamCacheGB)) GB", value: model.streamCacheGB, in: 5...200, step: 5)
                }
                LabeledContent("Zajęte", value: ByteCountFormatter.string(fromByteCount: model.cacheBytes, countStyle: .file))
            } header: {
                Text("Filmy z sieci")
            } footer: {
                Note("Cały film z YouTube gra od razu z sieci i zapisuje się na dysku. Gdy brakuje miejsca, znikają najdawniej oglądane.")
            }

            Section {
                if model.hasShadertoyKey {
                    LabeledContent("Klucz API") {
                        HStack {
                            Text("zapisany w pęku kluczy").foregroundStyle(.secondary)
                            Button("Usuń") { model.removeShadertoyKey() }
                        }
                    }
                } else {
                    LabeledContent("Klucz API") {
                        HStack {
                            SecureField("", text: $model.shadertoyKeyDraft).onSubmit { model.saveShadertoyKey() }
                            Button("Zapisz") { model.saveShadertoyKey() }.disabled(model.shadertoyKeyDraft.isEmpty)
                        }
                    }
                }
                Button("Dodaj shader ze Shadertoy…") { ShadertoyWindowController.shared.show() }
            } header: {
                Text("Shadertoy")
            } footer: {
                Note("Darmowy klucz: zaloguj się na shadertoy.com i utwórz aplikację w „Your Apps” (shadertoy.com/myapps). Klucz trafia tylko do Shadertoy, przy pobieraniu shadera.")
            }

            Section {
                if model.hasPixabayKey {
                    LabeledContent("Klucz API") {
                        HStack {
                            Text("zapisany w pęku kluczy").foregroundStyle(.secondary)
                            Button("Usuń") { model.removePixabayKey() }
                        }
                    }
                } else {
                    LabeledContent("Klucz API") {
                        HStack {
                            SecureField("", text: $model.pixabayKeyDraft).onSubmit { model.savePixabayKey() }
                            Button("Zapisz") { model.savePixabayKey() }.disabled(model.pixabayKeyDraft.isEmpty)
                        }
                    }
                    if let note = model.pixabayKeyNote {
                        Text(note).foregroundStyle(.orange)
                    }
                }
                Button("Szukaj filmów na Pixabay…") { PixabayWindowController.shared.show() }
            } header: {
                Text("Pixabay")
            } footer: {
                Note("Darmowy klucz: zaloguj się na pixabay.com i otwórz pixabay.com/api/docs, klucz jest przy parametrze „key”. Trafia tylko do Pixabay, przy wyszukiwaniu.")
            }

            Section {
                Toggle("Uruchamiaj przy logowaniu", isOn: model.loginItem)
                Button("Otwórz folder scen…") { NSWorkspace.shared.open(Paths.userScenes) }
            } header: {
                Text("Ogólne")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 420)
    }

    @ViewBuilder
    private func effectRows(_ target: SettingsModel.EffectTarget) -> some View {
        let effects = model.effects(target.id)
        LabeledContent("Scena", value: target.title)
        LabeledContent("Przyciemnienie") {
            HStack {
                Slider(value: model.effect(target.id, \.dim), in: 0...SceneEffects.maxDim) { editing in
                    if !editing { model.saveEffects(target.id) }
                }
                Text("\(Int((effects.dim * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
        LabeledContent("Rozmycie") {
            HStack {
                Slider(value: model.effect(target.id, \.blur), in: 0...1) { editing in
                    if !editing { model.saveEffects(target.id) }
                }
                Text("\(Int((effects.blur * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
        if !effects.isNone {
            Button("Bez efektów dla tej sceny") { model.clearEffects(target.id) }
        }
    }

    private func summary(_ effects: SceneEffects) -> String {
        var parts: [String] = []
        if effects.dim >= 0.005 { parts.append("przyciemnienie \(Int((effects.dim * 100).rounded()))%") }
        if effects.blur >= 0.005 { parts.append("rozmycie \(Int((effects.blur * 100).rounded()))%") }
        return parts.joined(separator: ", ")
    }
}
