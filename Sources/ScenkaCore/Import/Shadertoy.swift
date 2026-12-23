import Foundation

/// Shaders from Shadertoy (https://www.shadertoy.com) as web scenes.
///
/// A shader comes either from Shadertoy's API (needs the user's own key, and only
/// shaders whose authors published them with "Public + API") or as code the user
/// pasted. Either way the scene folder holds `shader.json` (the passes and their
/// inputs), the textures it uses, and a small `index.html` that loads Scenka's
/// shared player (`/__scenka/shadertoy.js`, served from the app).
public enum Shadertoy {
    /// What `shader.json` holds: everything the player needs, offline.
    public struct Document: Codable, Sendable, Hashable {
        public var id: String?
        public var name: String
        public var author: String?
        public var url: String?
        public var description: String?
        public var license: String?
        public var common: String?
        /// Buffers first (A–D, in Shadertoy's order), the image pass last.
        public var passes: [Pass]

        public init(id: String? = nil, name: String, author: String? = nil, url: String? = nil, description: String? = nil,
                    license: String? = nil, common: String? = nil, passes: [Pass]) {
            self.id = id
            self.name = name
            self.author = author
            self.url = url
            self.description = description
            self.license = license
            self.common = common
            self.passes = passes
        }
    }

    public struct Pass: Codable, Sendable, Hashable {
        /// `image` or `buffer`.
        public var type: String
        /// "A"…"D" for buffers.
        public var output: String?
        public var code: String
        public var inputs: [Input]

        public init(type: String, output: String? = nil, code: String, inputs: [Input] = []) {
            self.type = type
            self.output = output
            self.code = code
            self.inputs = inputs
        }
    }

    public struct Input: Codable, Sendable, Hashable {
        public var channel: Int
        /// `texture`, `buffer`, `keyboard`, `cubemap`, `volume`, or something the player shows as black.
        public var type: String
        /// Texture file in the scene folder (`textures/…`).
        public var file: String?
        /// Buffer "A"…"D".
        public var buffer: String?
        public var filter: String?
        public var wrap: String?
        public var vflip: Bool?
    }

    /// A shader fetched from the API, with the files to download for it.
    public struct Fetched: Sendable {
        public var document: Document
        /// Address on shadertoy.com → file name in `textures/`.
        public var textures: [(url: URL, file: String)]
        public var thumbnail: URL?
        /// Inputs the player cannot show (music, video, webcam…): drawn black.
        public var unsupported: [String]
    }

    public enum Failure: Error, CustomStringConvertible, Equatable {
        case noKey
        case notAShaderLink
        /// The API answered with an error, e.g. the shader is not published for the API.
        case api(String)
        case badResponse
        case noImagePass
        case noCode

        public var description: String {
            switch self {
            case .noKey: return "Brak klucza API Shadertoy (Ustawienia › Shadertoy)."
            case .notAShaderLink: return "To nie wygląda na link do shadera (shadertoy.com/view/…)."
            case .api(let message):
                if message.lowercased().contains("not found") {
                    return "Shadertoy nie udostępnia tego shadera przez API (autor wybrał „Public” bez „API”). Skopiuj kod z zakładki Image i wklej go niżej."
                }
                if message.lowercased().contains("key") { return "Shadertoy nie przyjął klucza API: \(message)" }
                return "Shadertoy: \(message)"
            case .badResponse: return "Shadertoy odpowiedział czymś, czego Scenka nie rozumie."
            case .noImagePass: return "Shader nie ma przebiegu Image."
            case .noCode: return "Wklej kod shadera (funkcja mainImage)."
            }
        }
    }

    // MARK: - Links

    /// The shader id from `https://www.shadertoy.com/view/XsXXDn` (or `/embed/…`).
    public static func shaderID(from link: String) -> String? {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http",
              isShadertoyHost(url.host) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2, ["view", "embed"].contains(parts[0].lowercased()) else { return nil }
        return isShaderID(parts[1]) ? parts[1] : nil
    }

    /// Shadertoy ids are short, letters and digits only (they become folder names).
    public static func isShaderID(_ id: String) -> Bool {
        (4...16).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isShadertoyHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "shadertoy.com" || host.hasSuffix(".shadertoy.com")
    }

    public static func sceneID(forShader id: String) -> String { "st-\(id)" }

    // MARK: - API

    public static func fetch(id: String, key: String) async throws -> Fetched {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.noKey }
        var components = URLComponents(string: "https://www.shadertoy.com/api/v1/shaders/\(id)")!
        components.queryItems = [URLQueryItem(name: "key", value: trimmed)]
        guard let url = components.url else { throw Failure.notAShaderLink }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, _) = try await URLSession.shared.data(for: request)
        return try parse(api: data)
    }

    /// Reads the API's answer: `{"Shader": {"info": …, "renderpass": […]}}` or `{"Error": "…"}`.
    public static func parse(api data: Data) throws -> Fetched {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.badResponse }
        if let error = root["Error"] as? String { throw Failure.api(error) }
        guard let shader = root["Shader"] as? [String: Any],
              let info = shader["info"] as? [String: Any],
              let passes = shader["renderpass"] as? [[String: Any]] else { throw Failure.badResponse }

        // The id becomes a folder name: only Shadertoy's own form.
        let id = (info["id"] as? String).flatMap { isShaderID($0) ? $0 : nil }
        // Output ids of the buffers → "A"…"D", from the passes' names ("Buffer A").
        var bufferOfOutput: [String: String] = [:]
        for pass in passes where (pass["type"] as? String) == "buffer" {
            guard let letter = (pass["name"] as? String)?.split(separator: " ").last.map(String.init),
                  ["A", "B", "C", "D"].contains(letter) else { continue }
            for output in pass["outputs"] as? [[String: Any]] ?? [] {
                if let outputID = stringID(output["id"]) { bufferOfOutput[outputID] = letter }
            }
        }

        var common: String?
        var result: [Pass] = []
        var textures: [(url: URL, file: String)] = []
        var unsupported: [String] = []
        for pass in passes {
            let type = pass["type"] as? String ?? ""
            let code = pass["code"] as? String ?? ""
            switch type {
            case "common":
                common = code
                continue
            case "image", "buffer":
                break
            default:
                unsupported.append(type == "sound" ? "dźwięk" : type)
                continue
            }
            var inputs: [Input] = []
            for raw in pass["inputs"] as? [[String: Any]] ?? [] {
                let channel = raw["channel"] as? Int ?? 0
                let ctype = raw["ctype"] as? String ?? raw["type"] as? String ?? ""
                let sampler = raw["sampler"] as? [String: Any] ?? [:]
                var input = Input(channel: channel, type: ctype, file: nil, buffer: nil,
                                  filter: sampler["filter"] as? String, wrap: sampler["wrap"] as? String,
                                  vflip: (sampler["vflip"] as? String).map { $0 == "true" } ?? sampler["vflip"] as? Bool)
                switch ctype {
                case "texture":
                    if let src = raw["src"] as? String ?? raw["filepath"] as? String,
                       let url = URL(string: src, relativeTo: URL(string: "https://www.shadertoy.com")!)?.absoluteURL,
                       url.scheme == "https", isShadertoyHost(url.host) {
                        let file = "textures/" + safeFileName(url.lastPathComponent)
                        if !textures.contains(where: { $0.file == file }) { textures.append((url, file)) }
                        input.file = file
                    } else {
                        input.type = "missing"
                    }
                case "buffer":
                    input.buffer = stringID(raw["id"]).flatMap { bufferOfOutput[$0] }
                    if input.buffer == nil { input.type = "missing" }
                case "keyboard":
                    break
                default:
                    unsupported.append(ctype)
                }
                inputs.append(input)
            }
            let output = type == "buffer" ? (pass["name"] as? String)?.split(separator: " ").last.map(String.init) : nil
            result.append(Pass(type: type, output: output, code: code, inputs: inputs.sorted { $0.channel < $1.channel }))
        }
        // Buffers A–D, then the image.
        result.sort { order($0) < order($1) }
        guard result.contains(where: { $0.type == "image" }) else { throw Failure.noImagePass }

        let document = Document(
            id: id,
            name: (info["name"] as? String).map(cleanTitle) ?? "Shader",
            author: info["username"] as? String,
            url: id.map { "https://www.shadertoy.com/view/\($0)" },
            description: info["description"] as? String,
            license: license(in: ([common] + result.map(\.code)).compactMap { $0 }.joined(separator: "\n")),
            common: common,
            passes: result
        )
        let thumbnail = id.flatMap { URL(string: "https://www.shadertoy.com/media/shaders/\($0).jpg") }
        return Fetched(document: document, textures: textures, thumbnail: thumbnail,
                       unsupported: Array(Set(unsupported)).sorted())
    }

    /// Code pasted from the Image tab (a single pass, no inputs).
    public static func document(code: String, name: String, link: String?) throws -> Document {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("mainImage") else { throw Failure.noCode }
        let id = link.flatMap(shaderID(from:))
        return Document(id: id, name: name.isEmpty ? "Mój shader" : cleanTitle(name), author: nil,
                        url: id.map { "https://www.shadertoy.com/view/\($0)" },
                        license: license(in: trimmed), passes: [Pass(type: "image", code: trimmed)])
    }

    // MARK: - Installing

    /// The scene id a document gets.
    public static func sceneID(for document: Document) -> String {
        document.id.map(sceneID(forShader:)) ?? "st-code-\(stableID(document))"
    }

    /// Writes a complete scene folder (for the preview, then for the library).
    /// `textures` are downloaded files; their names were made by `parse`.
    public static func write(_ document: Document, textures: [(file: String, data: Data)], thumbnail: Data?, to folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("textures"), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(document).write(to: folder.appendingPathComponent("shader.json"), options: .atomic)
        try Data(indexHTML.utf8).write(to: folder.appendingPathComponent("index.html"), options: .atomic)
        for texture in textures {
            let name = safeFileName((texture.file as NSString).lastPathComponent)
            try texture.data.write(to: folder.appendingPathComponent("textures/\(name)"), options: .atomic)
        }
        if let thumbnail { try thumbnail.write(to: folder.appendingPathComponent("thumb.jpg"), options: .atomic) }
        let manifest = SceneManifest(
            schema: 1, id: sceneID(for: document), title: document.name, kind: .web, entry: "index.html",
            thumbnail: thumbnail == nil ? nil : "thumb.jpg", tags: ["shader", "shadertoy"],
            web: WebOptions(query: nil, allowNetwork: false, paramsAsQuery: nil, pointer: true),
            source: SceneSource(type: "shadertoy", url: document.url, title: document.name, author: document.author,
                                license: document.license ?? "CC BY-NC-SA 3.0 (domyślna licencja Shadertoy)")
        )
        try VideoImporter.write(manifest, to: folder)
    }

    /// Moves a folder made by `write` into the user's scenes; returns the scene id.
    @discardableResult
    public static func install(folder: URL) throws -> String {
        let data = try Data(contentsOf: folder.appendingPathComponent("scene.json"))
        let manifest = try JSONDecoder().decode(SceneManifest.self, from: data)
        let fm = FileManager.default
        try fm.createDirectory(at: Paths.userScenes, withIntermediateDirectories: true)
        let target = Paths.userScenes.appendingPathComponent(manifest.id, isDirectory: true)
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: folder)
        } else {
            try fm.moveItem(at: folder, to: target)
        }
        return manifest.id
    }

    /// A new title for a scene folder made by `write` (the name typed for pasted code).
    public static func setTitle(_ title: String, in folder: URL) throws {
        let file = folder.appendingPathComponent("scene.json")
        var manifest = try JSONDecoder().decode(SceneManifest.self, from: Data(contentsOf: file))
        manifest.title = cleanTitle(title)
        manifest.source?.title = manifest.title
        try VideoImporter.write(manifest, to: folder)
    }

    /// A fresh temporary folder for a scene being prepared.
    public static func stagingFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("scenka-shader-\(UUID().uuidString)", isDirectory: true)
    }

    /// The page: a canvas and Scenka's shared player.
    static let indexHTML = """
    <!doctype html>
    <html><head><meta charset="utf-8">
    <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}canvas{display:block;width:100%;height:100%}</style>
    </head><body><canvas></canvas><script src="/__scenka/shadertoy.js"></script></body></html>
    """

    // MARK: - Helpers

    private static func order(_ pass: Pass) -> Int {
        pass.type == "image" ? 10 : ["A", "B", "C", "D"].firstIndex(of: pass.output ?? "") ?? 5
    }

    private static func stringID(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func safeFileName(_ name: String) -> String {
        let cleaned = String(name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }.prefix(100))
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? "texture.png" : cleaned
    }

    private static func cleanTitle(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
    }

    /// A license named in the code's comments, if any (Shadertoy's default is CC BY-NC-SA 3.0).
    static func license(in code: String) -> String? {
        let patterns = ["CC0", "MIT License", "MIT license", "Creative Commons Attribution-NonCommercial-ShareAlike",
                        "CC BY-NC-SA", "CC BY-SA", "CC BY", "Unlicense", "Apache License", "public domain", "Public Domain"]
        let head = String(code.prefix(4000))
        return patterns.first { head.contains($0) }
    }

    private static func stableID(_ document: Document) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in (document.passes.map(\.code).joined() + document.name).utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return String(hash, radix: 36)
    }
}
