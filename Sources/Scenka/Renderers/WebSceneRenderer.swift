import AppKit
import WebKit
import ScenkaCore

/// Rules that block network access for web scenes (they run offline by default).
enum WebContentRules {
    private static var list: WKContentRuleList?
    private static var compiling = false
    private static var waiting: [() -> Void] = []

    static var blockNetwork: WKContentRuleList? { list }

    static func whenReady(_ action: @escaping () -> Void) {
        if list != nil { action(); return }
        waiting.append(action)
        guard !compiling else { return }
        compiling = true
        let rules = """
        [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]
        """
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "scenka-offline", encodedContentRuleList: rules) { compiled, error in
            DispatchQueue.main.async {
                if let error { Log.render.error("Reguły offline: \(String(describing: error), privacy: .public)") }
                list = compiled
                compiling = false
                let actions = waiting
                waiting.removeAll()
                actions.forEach { $0() }
            }
        }
    }
}

/// Serves scene files to WKWebView under `scenka-scene://scene/<path>`.
/// No access outside the scene folder, also not through a symbolic link
/// inside it (paths are compared after resolving links). `/__scenka/<file>`
/// comes from the app's own `Web` folder (shared players, read-only).
final class SceneSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "scenka-scene"
    private static let sharedPrefix = "/__scenka/"
    private let root: URL
    private let shared: URL?

    init(root: URL) {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        self.shared = Bundle.main.resourceURL?.appendingPathComponent("Web", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        var relative = url.path.removingPercentEncoding ?? url.path
        var base = root
        if relative.hasPrefix(Self.sharedPrefix), let shared {
            base = shared
            relative = String(relative.dropFirst(Self.sharedPrefix.count))
        }
        let file = base.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(base.path + "/"), let data = try? Data(contentsOf: file) else {
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: [:])!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didFinish()
            return
        }
        let headers = [
            "Content-Type": SceneSchemeHandler.mimeType(for: file.pathExtension),
            "Content-Length": String(data.count),
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-cache",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "wasm": return "application/wasm"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        default: return "text/plain; charset=utf-8"
        }
    }
}

/// Weak proxy: WKUserContentController holds its message handler strongly.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Script injected into every web scene before its own code:
/// - console messages and JS errors go to the app log,
/// - `scenka:pause` / `scenka:resume` stop and resume requestAnimationFrame
///   (the last frame stays on screen and the page uses no CPU/GPU),
/// - `scenka:fps` caps the frame rate (the display may run at 120 Hz),
/// - `__scenkaSnapshot()` grabs the canvas right after the page's frame,
///   while the WebGL buffer is still intact (no costly preserveDrawingBuffer).
private let webScenePrelude = """
(() => {
  const post = (level, args) => {
    try {
      const text = Array.from(args).map(a => {
        if (a instanceof Error) return a.stack || String(a);
        if (typeof a === 'object') { try { return JSON.stringify(a); } catch (e) { return String(a); } }
        return String(a);
      }).join(' ');
      window.webkit.messageHandlers.scenka.postMessage({ level, text: text.slice(0, 2000) });
    } catch (e) {}
  };
  for (const level of ['log', 'info', 'warn', 'error']) {
    const original = console[level].bind(console);
    console[level] = (...args) => { post(level, args); original(...args); };
  }
  window.addEventListener('error', e => post('error', [e.message + ' @ ' + e.filename + ':' + e.lineno]));
  window.addEventListener('unhandledrejection', e => post('error', ['Promise: ', e.reason]));

  const nativeRAF = window.requestAnimationFrame.bind(window);
  let paused = false;
  let parked = [];
  let minInterval = 0;
  let lastFrame = -1e9;
  let pendingGrab = null;
  let grabQuality = 0.9;
  const grabNow = () => {
    if (!pendingGrab) return;
    const resolve = pendingGrab; pendingGrab = null;
    const canvas = document.querySelector('canvas');
    try { resolve(canvas ? canvas.toDataURL('image/jpeg', grabQuality) : null); } catch (e) { resolve(null); }
  };
  const schedule = (cb) => nativeRAF(function tick(t) {
    if (paused) { parked.push(cb); return; }
    // Callbacks from the same frame (identical t) always run.
    if (minInterval > 0 && t !== lastFrame && t - lastFrame < minInterval - 2) { nativeRAF(tick); return; }
    lastFrame = t;
    cb(t);
    grabNow();   // right after the page's frame: the WebGL buffer is still intact
  });
  window.requestAnimationFrame = (cb) => {
    if (paused) { parked.push(cb); return 0; }
    return schedule(cb);
  };
  window.addEventListener('scenka:pause', () => { paused = true; });
  window.addEventListener('scenka:resume', () => {
    paused = false;
    const waiting = parked; parked = [];
    waiting.forEach(cb => schedule(cb));
  });
  window.addEventListener('scenka:fps', (e) => {
    const fps = Number(e.detail) || 0;
    minInterval = fps > 0 ? 1000 / fps : 0;
  });

  window.__scenkaSnapshot = (quality) => new Promise((resolve) => {
    grabQuality = quality;
    pendingGrab = resolve;
    if (paused) {
      // Paused: draw one frame of the page and grab it in the same callback.
      const waiting = parked; parked = [];
      nativeRAF((t) => { waiting.forEach(cb => cb(t)); grabNow(); });
    }
    // A page that does not draw with requestAnimationFrame: grab whatever is there.
    setTimeout(() => { if (pendingGrab === resolve) grabNow(); }, 1500);
  });
})();
"""

/// Renders a `kind: web` scene in WKWebView. On pause it stops the page's
/// requestAnimationFrame, so the last frame stays on screen and drawing costs nothing.
final class WebSceneRenderer: NSObject, SceneRenderer, WKNavigationDelegate, WKScriptMessageHandler {
    private let pkg: ScenePackage
    private let values: [String: ParamValue]
    private let container = NSView()
    private let webView: WKWebView
    private let handler: SceneSchemeHandler
    var view: NSView { container }
    var onReady: (() -> Void)?

    private var paused = false
    private var stopped = false
    private var loaded = false
    private var maxFPS = 60
    private var blurRadius: CGFloat = 0
    /// Pages that asked for the cursor (`web.pointer`) get it about 30 times a second while it moves.
    private var pointerTimer: Timer?
    private var lastPointer: (x: Double, y: Double, active: Bool)?
    /// Errors from the page (the Shadertoy window shows them).
    var onPageError: ((String) -> Void)?

    init(pkg: ScenePackage, values: [String: ParamValue]) throws {
        guard pkg.manifest.entry != nil else { throw RendererError.missingEntry(pkg.id) }
        self.pkg = pkg
        self.values = values
        self.handler = SceneSchemeHandler(root: pkg.folder)

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: SceneSchemeHandler.scheme)
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(
            WKUserScript(source: webScenePrelude, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        configuration.userContentController.add(WeakMessageHandler(self), name: "scenka")
        webView.navigationDelegate = self
        // Only the engine decides about pausing (lock, occlusion, energy). Without
        // this, WebKit treats a window under the desktop icons as occluded in some
        // situations (e.g. the remote-session curtain) and stops drawing the page on its own.
        if webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) {
            webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        }
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .black
        webView.isInspectable = true
        webView.autoresizingMask = [.width, .height]

        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.addSubview(webView)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let level = body["level"] as? String ?? "log"
        let text = body["text"] as? String ?? ""
        if level == "error" {
            onPageError?(text)
            Log.render.error("JS [\(self.pkg.id, privacy: .public)]: \(text, privacy: .public)")
        } else {
            Log.render.info("JS [\(self.pkg.id, privacy: .public)] \(level, privacy: .public): \(text, privacy: .public)")
        }
    }

    /// `scenka-scene://scene/<entry>?<query>`: a fixed query plus the parameters (Rezmason/matrix reads them from the URL).
    private var pageURL: URL? {
        guard let entry = pkg.manifest.entry else { return nil }
        var components = URLComponents()
        components.scheme = SceneSchemeHandler.scheme
        components.host = "scene"
        components.path = "/" + entry
        var items: [URLQueryItem] = []
        if let base = pkg.manifest.web?.query, !base.isEmpty {
            items += URLComponents(string: "x:/?" + base)?.queryItems ?? []
        }
        if pkg.manifest.web?.paramsAsQuery ?? false {
            for key in values.keys.sorted() {
                guard let value = values[key] else { continue }
                items.removeAll { $0.name == key }
                items.append(URLQueryItem(name: key, value: value.queryString))
            }
        }
        components.queryItems = items.isEmpty ? nil : items
        return components.url
    }

    func start() {
        webView.frame = container.bounds
        let allowNetwork = pkg.manifest.web?.allowNetwork ?? false
        WebContentRules.whenReady { [weak self] in
            guard let self, !self.stopped, let url = self.pageURL else { return }
            if !allowNetwork {
                if let rules = WebContentRules.blockNetwork {
                    self.webView.configuration.userContentController.add(rules)
                } else if !self.pkg.isBundled {
                    // Without the rules the page would reach the network: only Scenka's own scenes may run then.
                    Log.render.error("Web \(self.pkg.id, privacy: .public): brak reguł offline, nie wczytuję")
                    return
                }
            }
            Log.render.info("Web: \(url.absoluteString, privacy: .public)")
            self.webView.load(URLRequest(url: url))
        }
    }

    func setPaused(_ newValue: Bool) {
        guard newValue != paused else { return }
        paused = newValue
        guard loaded else { return }   // after loading, didFinish applies the current state
        applyPauseState()
    }

    private func applyPauseState() {
        if paused {
            dispatch("scenka:pause")
            webView.pauseAllMediaPlayback(completionHandler: nil)
        } else {
            dispatch("scenka:resume")
        }
    }

    func setMaxFPS(_ fps: Int) {
        guard fps != maxFPS else { return }
        maxFPS = fps
        if loaded { sendFPS() }
    }

    /// Blur as a CSS filter in the page: WebKit draws the page in its own process,
    /// so the blur goes where the page is drawn, not on a parent layer.
    func setBlur(_ radius: CGFloat) -> Bool {
        blurRadius = radius
        if loaded { applyBlur() }
        return true
    }

    private func applyBlur() {
        let filter = blurRadius > 0 ? String(format: "blur(%.1fpx)", Double(blurRadius)) : ""
        webView.evaluateJavaScript("document.documentElement.style.filter = '\(filter)'", completionHandler: nil)
    }

    private func sendFPS() {
        webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('scenka:fps', { detail: \(maxFPS) }))", completionHandler: nil)
    }

    private func startPointer() {
        guard pkg.manifest.web?.pointer == true, pointerTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.sendPointer() }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    private func sendPointer() {
        guard loaded, !paused, let window = webView.window, let sample = CursorTracker.shared.sample() else { return }
        let local = webView.convert(window.convertPoint(fromScreen: sample.location), from: nil)
        let bounds = webView.bounds
        let x = Double(local.x / max(1, bounds.width)), y = Double(1 - local.y / max(1, bounds.height))
        let inside = (0...1).contains(x) && (0...1).contains(y)
        let active = sample.active && inside
        // Only changes go to the page, and only while the cursor counts (or just stopped counting).
        if let last = lastPointer, last.x == x, last.y == y, last.active == active { return }
        if !active, lastPointer?.active != true { return }
        lastPointer = (x, y, active)
        let script = String(format: "window.dispatchEvent(new CustomEvent('scenka:pointer', { detail: { x: %.5f, y: %.5f, active: %@ } }))",
                            x, y, active ? "true" : "false")
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func stop() {
        stopped = true
        pointerTimer?.invalidate()
        pointerTimer = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "scenka")
        webView.loadHTMLString("", baseURL: nil)
    }

    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        // The canvas grabbed right after the page's frame; if the page has no canvas, a WebKit snapshot.
        webView.callAsyncJavaScript("return await window.__scenkaSnapshot(0.92);", arguments: [:], in: nil, in: .page) { [weak self] result in
            if case .success(let value) = result,
               let dataURL = value as? String,
               let comma = dataURL.firstIndex(of: ","),
               let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                completion(image)
                return
            }
            guard let self else { completion(nil); return }
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = true
            self.webView.takeSnapshot(with: configuration) { image, error in
                if let error { Log.render.error("Migawka web: \(String(describing: error), privacy: .public)") }
                completion(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }
    }

    private func dispatch(_ event: String) {
        webView.evaluateJavaScript("window.dispatchEvent(new Event('\(event)'))", completionHandler: nil)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !stopped else { return }
        loaded = true
        sendFPS()
        if blurRadius > 0 { applyBlur() }
        startPointer()
        // WebGL needs a moment for its first frames: only then the crossfade (and a possible pause).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.stopped else { return }
            self.onReady?()
            if self.paused { self.applyPauseState() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.logDiagnostics() }
    }

    /// One log line describing the page state (canvas, WebGL, document size).
    private func logDiagnostics() {
        guard !stopped else { return }
        let script = """
        (() => {
          const c = document.querySelector('canvas');
          let gl = null;
          if (c) { try { gl = c.getContext('webgl2') || c.getContext('webgl'); } catch (e) {} }
          return JSON.stringify({
            canvas: c ? [c.width, c.height, c.clientWidth, c.clientHeight] : null,
            gl: gl ? (gl.getParameter(gl.VERSION) + ' / lost=' + gl.isContextLost()) : null,
            body: [document.body.clientWidth, document.body.clientHeight],
            dpr: window.devicePixelRatio, hidden: document.hidden, url: location.href.slice(0, 80)
          });
        })()
        """
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self else { return }
            if let error {
                Log.render.error("Diagnostyka [\(self.pkg.id, privacy: .public)]: \(String(describing: error), privacy: .public)")
            } else {
                Log.render.info("Diagnostyka [\(self.pkg.id, privacy: .public)]: \(String(describing: result ?? "nil"), privacy: .public)")
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Log.render.error("Web: błąd \(String(describing: error), privacy: .public)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Log.render.error("Web: błąd ładowania \(String(describing: error), privacy: .public)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page process crashed (e.g. GPU): reload it.
        Log.render.error("Web: proces strony zakończony, przeładowuję")
        if !stopped, let url = pageURL { webView.load(URLRequest(url: url)) }
    }
}
