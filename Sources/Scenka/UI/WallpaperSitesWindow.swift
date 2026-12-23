import AppKit
import ScenkaCore
import SwiftUI
import WebKit

/// "Tapety ze stron": MoeWalls and MotionBGs in Scenka's own browser. The user
/// clicks the site's download button; the video goes to Cache/Downloads and
/// on into the import window (crop for 21:9, smooth loop).
///
/// The browser keeps nothing after closing (no cookies, no history), stays on
/// the two sites (other pages, mostly ads, are stopped with a note) and opens
/// no pop-ups of other sites. Pages get no bridge to Scenka.
@MainActor
final class WallpaperSitesWindowController: NSObject, NSWindowDelegate {
    static let shared = WallpaperSitesWindowController()

    private var window: NSWindow?
    private var model: WallpaperSitesModel?

    /// `url`: a page of one of the sites; anything else opens the last site used.
    func show(url: URL? = nil) {
        let page = url.flatMap { WallpaperSite.site(for: $0) != nil ? $0 : nil }
        if let window, let model {
            if let page { model.open(page) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        FileDownload.cleanOld()
        let model = WallpaperSitesModel()
        model.open(page ?? model.lastSite.home)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Tapety ze stron"
        window.contentMinSize = NSSize(width: 900, height: 600)
        window.contentView = NSHostingView(rootView: WallpaperSitesView(model: model))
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

    // MARK: Test aids (scenka://sites-test, debug switch only)

    func logState() {
        guard let model else {
            Log.app.info("Strony: okno zamknięte")
            return
        }
        Log.app.info("Strony: \(model.webView.url?.absoluteString ?? "-", privacy: .public) · „\(model.webView.title ?? "", privacy: .public)” · ładuje: \(model.isLoading, privacy: .public) · pobieranie: \(model.transfer.map { "\($0.name) \($0.bytes) B" } ?? "-", privacy: .public) · uwaga: \(model.notice?.text ?? "-", privacy: .public)")
    }

    /// Clicks an element of the page the way the user would (the page's own handlers run).
    func testClick(_ selector: String) {
        guard let model else { return }
        let literal = (try? String(data: JSONEncoder().encode(selector), encoding: .utf8)) ?? "\"\""
        model.webView.evaluateJavaScript("(function(){var e=document.querySelector(\(literal)); if(!e) return 'brak'; e.click(); return 'ok';})()") { result, error in
            Log.app.info("Strony: klik \(selector, privacy: .public) → \(error.map { String(describing: $0) } ?? String(describing: result ?? "-"), privacy: .public)")
        }
    }

    /// The page (Cache/Snapshots/sites-page.png) and the window around it (sites-window.png).
    func writeSnapshot() {
        guard let model, let view = window?.contentView else { return }
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: Paths.snapshots.appendingPathComponent("sites-window.png"))
        }
        model.webView.takeSnapshot(with: nil) { image, _ in
            guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
            try? rep.representation(using: .png, properties: [:])?.write(to: Paths.snapshots.appendingPathComponent("sites-page.png"))
        }
    }
}

@MainActor
final class WallpaperSitesModel: NSObject, ObservableObject {
    struct Transfer {
        var name: String
        var bytes: Int64 = 0
        var total: Int64?
        var fraction: Double? {
            guard let total, total > 0 else { return nil }
            return min(1, Double(bytes) / Double(total))
        }
    }

    struct Notice {
        var text: String
        var isError = false
        /// A page outside the sites, for "Otwórz w przeglądarce".
        var link: URL?
    }

    let webView: WKWebView
    @Published private(set) var site = WallpaperSite.all[0]
    /// The address field: the page shown, set when a page opens (not while typing).
    @Published var address = ""
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    @Published private(set) var transfer: Transfer?
    @Published var notice: Notice?

    /// The page shown now: where a download is credited to.
    private var page: (url: URL, title: String?)?
    private var download: WKDownload?
    private var downloadFile: URL?
    private var downloadPage: (url: URL, title: String?)?
    private var observations: [NSKeyValueObservation] = []
    private var progressObservation: NSKeyValueObservation?

    private static let lastSiteKey = "wallpaperSite"

    var lastSite: WallpaperSite {
        WallpaperSite.site(id: UserDefaults.standard.string(forKey: Self.lastSiteKey)) ?? WallpaperSite.all[0]
    }

    override init() {
        let config = WKWebViewConfiguration()
        // Nothing stays after the window closes: no cookies, cache or local storage.
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        observations = [
            webView.observe(\.url) { [weak self] _, _ in DispatchQueue.main.async { self?.syncState() } },
            webView.observe(\.title) { [weak self] _, _ in DispatchQueue.main.async { self?.syncState() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in DispatchQueue.main.async { self?.syncState() } },
            webView.observe(\.canGoForward) { [weak self] _, _ in DispatchQueue.main.async { self?.syncState() } },
            webView.observe(\.isLoading) { [weak self] _, _ in DispatchQueue.main.async { self?.syncState() } },
        ]
    }

    func open(_ url: URL) {
        guard WallpaperSite.site(for: url) != nil else { return }
        notice = nil
        webView.load(URLRequest(url: url))
    }

    /// The address field: a link to one of the sites.
    func open(text: String) {
        if let url = WallpaperSite.link(text) {
            open(url)
        } else {
            notice = Notice(text: "To nie jest link do \(WallpaperSite.all.map(\.name).joined(separator: " ani ")).", isError: true)
        }
    }

    func openInBrowser() {
        if let url = notice?.link ?? webView.url { NSWorkspace.shared.open(url) }
    }

    func cancelDownload() {
        download?.cancel { _ in }
        finishTransfer(removeFile: true)
        notice = Notice(text: "Anulowano pobieranie.")
    }

    func close() {
        if download != nil { cancelDownload() }
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    private func syncState() {
        if let url = webView.url {
            if let site = WallpaperSite.site(for: url), site != self.site {
                self.site = site
                UserDefaults.standard.set(site.id, forKey: Self.lastSiteKey)
            }
            if let title = webView.title, !title.isEmpty, page?.url == url { page?.title = title }
        }
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
    }

    private func finishTransfer(removeFile: Bool) {
        if removeFile, let folder = downloadFile?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: folder)
        }
        progressObservation = nil
        download = nil
        downloadFile = nil
        downloadPage = nil
        transfer = nil
    }

    private static func isVideoResponse(_ response: URLResponse) -> Bool {
        let mime = response.mimeType?.lowercased() ?? ""
        let disposition = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        return mime.hasPrefix("video/") || disposition.hasPrefix("attachment")
    }
}

extension WallpaperSitesModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel)
            return
        }
        // Frames of the page (ads, consent, captcha) load as in any browser.
        if navigationAction.targetFrame?.isMainFrame == false {
            decisionHandler(["https", "about", "data", "blob"].contains(scheme) ? .allow : .cancel)
            return
        }
        guard scheme == "https" else {
            decisionHandler(.cancel)
            return
        }
        // Other sites are stopped once they answer with a page (see below):
        // a download may come through a redirect to a file server.
        decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let response = navigationResponse.response
        guard navigationResponse.isForMainFrame else {
            decisionHandler(navigationResponse.canShowMIMEType && !Self.isVideoResponse(response) ? .allow : .cancel)
            return
        }
        if Self.isVideoResponse(response) || !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        if let url = response.url, WallpaperSite.site(for: url) == nil {
            decisionHandler(.cancel)
            notice = Notice(text: "Zatrzymano przejście poza \(site.name), na \(url.host ?? "inną stronę") (często to reklama).",
                            link: url)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let url = webView.url {
            page = (url, nil)
            address = url.absoluteString
        }
        if notice?.isError == true || notice?.link != nil { notice = nil }
        syncState()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    private func report(_ error: Error) {
        let error = error as NSError
        // Cancelled, or a page that turned into a download: not failures.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && [102, 204].contains(error.code) { return }
        notice = Notice(text: "Nie udało się otworzyć strony: \(error.localizedDescription)", isError: true)
    }
}

extension WallpaperSitesModel: WKUIDelegate {
    /// Pop-ups: the sites open their download links in a new tab; those load
    /// here (they turn into downloads). Pop-ups of other sites are dropped.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url, WallpaperSite.site(for: url) != nil else { return nil }
        let request = navigationAction.request
        // After the page's click handler is done: it may still send this window elsewhere.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.webView.load(request)
        }
        return nil
    }
}

extension WallpaperSitesModel: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard self.download == nil else {
            notice = Notice(text: "Poczekaj, aż skończy się pobieranie „\(transfer?.name ?? "")”.", isError: true)
            completionHandler(nil)
            return
        }
        let total = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        if let total, total > WallpaperSite.maxDownloadBytes {
            notice = Notice(text: "Ten plik ma \(Self.size(total)), to za dużo jak na tapetę.", isError: true)
            completionHandler(nil)
            return
        }
        guard let name = WallpaperSite.fileName(suggested: suggestedFilename, mimeType: response.mimeType) else {
            notice = Notice(text: "„\(suggestedFilename)” to nie film, więc go nie pobieram.", isError: true)
            completionHandler(nil)
            return
        }
        do {
            let file = try FileDownload.newFolder().appendingPathComponent(name)
            self.download = download
            downloadFile = file
            downloadPage = page
            transfer = Transfer(name: name, total: total)
            notice = nil
            Log.app.info("Strony: pobieranie \(name, privacy: .public) z \(response.url?.host ?? "-", privacy: .public)")
            progressObservation = download.progress.observe(\.completedUnitCount) { [weak self] progress, _ in
                let done = progress.completedUnitCount
                let all = progress.totalUnitCount
                DispatchQueue.main.async {
                    guard let self, self.download === download else { return }
                    self.transfer?.bytes = done
                    if all > 0 { self.transfer?.total = all }
                    if done > WallpaperSite.maxDownloadBytes {
                        self.cancelDownload()
                        self.notice = Notice(text: "Plik przekroczył \(Self.size(WallpaperSite.maxDownloadBytes)), przerwałem pobieranie.", isError: true)
                    }
                }
            }
            completionHandler(file)
        } catch {
            notice = Notice(text: "Nie mogę zapisać pliku: \(error.localizedDescription)", isError: true)
            completionHandler(nil)
        }
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  decisionHandler: @escaping @MainActor (WKDownload.RedirectPolicy) -> Void) {
        decisionHandler(request.url?.scheme?.lowercased() == "https" ? .allow : .cancel)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard download === self.download, let file = downloadFile else { return }
        let page = downloadPage
        let name = transfer?.name ?? file.lastPathComponent
        finishTransfer(removeFile: false)
        let site = page.flatMap { WallpaperSite.site(for: $0.url) } ?? self.site
        let source = SceneSource(type: site.id, url: page?.url.absoluteString,
                                 title: WallpaperSite.cleanTitle(page?.title), license: WallpaperSite.license)
        Log.app.info("Strony: pobrano \(name, privacy: .public)")
        notice = Notice(text: "Pobrano „\(name)”. Dokończ dodawanie w oknie „Dodaj tapetę”.")
        ImportWindowController.shared.show(file: file, source: source)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard download === self.download else { return }
        finishTransfer(removeFile: true)
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        notice = Notice(text: "Pobieranie nie powiodło się: \(error.localizedDescription)", isError: true)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct WallpaperSitesView: View {
    @ObservedObject var model: WallpaperSitesModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            Divider()
            WebViewHost(webView: model.webView)
            Divider()
            footer
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("Strona", selection: Binding(
                get: { model.site.id },
                set: { id in if let site = WallpaperSite.site(id: id) { model.open(site.home) } }
            )) {
                ForEach(WallpaperSite.all) { site in Text(site.name).tag(site.id) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button { model.webView.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!model.canGoBack)
                .help("Wstecz")
            Button { model.webView.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!model.canGoForward)
                .help("Dalej")
            Button {
                if model.isLoading { model.webView.stopLoading() } else { model.webView.reload() }
            } label: { Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise") }
                .help(model.isLoading ? "Zatrzymaj" : "Odśwież")
            TextField("Link do tapety z MoeWalls lub MotionBGs", text: $model.address)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.open(text: model.address) }
            Button { model.openInBrowser() } label: { Image(systemName: "safari") }
                .help("Otwórz tę stronę w przeglądarce")
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let transfer = model.transfer {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                Text("Pobieranie „\(transfer.name)”").lineLimit(1).truncationMode(.middle)
                if let fraction = transfer.fraction {
                    ProgressView(value: fraction).frame(maxWidth: 260)
                    Text("\(WallpaperSitesModel.size(transfer.bytes)) z \(WallpaperSitesModel.size(transfer.total ?? 0))")
                        .monospacedDigit().foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                    Text(WallpaperSitesModel.size(transfer.bytes)).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Button("Anuluj") { model.cancelDownload() }
            }
        } else if let notice = model.notice {
            HStack(spacing: 10) {
                Image(systemName: notice.isError ? "exclamationmark.triangle" : (notice.link != nil ? "hand.raised" : "checkmark.circle"))
                    .foregroundStyle(notice.isError ? .orange : .secondary)
                Text(notice.text).lineLimit(2)
                Spacer()
                if notice.link != nil {
                    Button("Otwórz w przeglądarce") { model.openInBrowser() }
                }
                Button { model.notice = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Ukryj")
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("Otwórz tapetę i kliknij na jej stronie przycisk pobierania. Scenka pobierze film i otworzy okno dodawania (kadr, pętla).")
                Text("Te tapety to zwykle fan-art gier i anime bez podanej licencji: używaj ich tylko prywatnie. Okno nie zapisuje ciasteczek ani historii.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
