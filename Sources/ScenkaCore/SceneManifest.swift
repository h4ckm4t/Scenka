import Foundation

// A scene is a folder with a `scene.json` file plus its assets. This file
// defines the format of `scene.json`. Every field except `id`, `title` and
// `kind` is optional, so a minimal scene can be three lines of JSON.

public enum SceneKind: String, Codable, Sendable {
    /// Metal (MSL) shader compiled at runtime; the host provides the glyph atlas and bloom.
    case metal
    /// HTML/WebGL page served from the scene folder over `scenka-scene://`.
    case web
    /// Video file looped with no gap.
    case video
    /// Played from the network: a live HLS stream (YouTube Live via yt-dlp,
    /// webcams) or, with `stream.live = false`, a whole ordinary video in a loop.
    case stream
}

public enum FitMode: String, Codable, Sendable {
    /// Fill the whole screen and crop the edges (crop position set by `anchorX/anchorY`).
    case fill
    /// Show the whole frame on a blurred, enlarged background of the same video.
    case fitBlur
}

public struct SceneFit: Codable, Sendable, Hashable {
    public var mode: FitMode
    /// 0 = left edge, 0.5 = centre, 1 = right edge.
    public var anchorX: Double
    /// 0 = top edge, 0.5 = centre, 1 = bottom edge.
    public var anchorY: Double

    public init(mode: FitMode = .fill, anchorX: Double = 0.5, anchorY: Double = 0.5) {
        self.mode = mode
        self.anchorX = anchorX
        self.anchorY = anchorY
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(FitMode.self, forKey: .mode) ?? .fill
        anchorX = try c.decodeIfPresent(Double.self, forKey: .anchorX) ?? 0.5
        anchorY = try c.decodeIfPresent(Double.self, forKey: .anchorY) ?? 0.5
    }
}

/// A parameter value: a number, text or a boolean.
public enum ParamValue: Codable, Sendable, Hashable {
    case number(Double)
    case string(String)
    case bool(Bool)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let d = try? c.decode(Double.self) { self = .number(d); return }
        self = .string(try c.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .bool(let b): try c.encode(b)
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .number(let d): return d
        case .bool(let b): return b ? 1 : 0
        case .string(let s): return Double(s)
        }
    }

    /// The form used in a URL query (`0.75`, `60`, `true`, `classic`).
    public var queryString: String {
        switch self {
        case .number(let d):
            if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
            return String(d)
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        }
    }
}

public enum ParamType: String, Codable, Sendable {
    case float, int, color, bool, string, choice
}

/// A parameter the user can change (colour, speed, size…).
public struct SceneParam: Codable, Sendable, Hashable {
    public var key: String
    public var type: ParamType
    public var label: String?
    public var min: Double?
    public var max: Double?
    public var step: Double?
    public var `default`: ParamValue?
    public var options: [String]?
    public var optionLabels: [String]?
}

/// A named set of parameter values (e.g. "Classic", "Red pill").
public struct ScenePreset: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var values: [String: ParamValue]?
}

/// Where the scene came from: used for credits and for re-importing.
public struct SceneSource: Codable, Sendable, Hashable {
    /// `bundled`, `youtube`, `file`, `aerial`, `pexels`, `pixabay`, `shadertoy`…
    public var type: String
    public var url: String?
    public var title: String?
    public var author: String?
    public var start: Double?
    public var end: Double?
    public var license: String?

    public init(type: String, url: String? = nil, title: String? = nil, author: String? = nil,
                start: Double? = nil, end: Double? = nil, license: String? = nil) {
        self.type = type
        self.url = url
        self.title = title
        self.author = author
        self.start = start
        self.end = end
        self.license = license
    }
}

/// For `stream` scenes.
public struct StreamOptions: Codable, Sendable, Hashable {
    /// `false`: an ordinary video, played whole from the network in a loop.
    /// Default `true`: a live broadcast.
    public var live: Bool?
    /// Ordinary videos only: keep a copy in `Cache/Streams`, so later loops,
    /// offline use and the lock screen play from disk. Default `true`.
    public var cache: Bool?

    public init(live: Bool? = nil, cache: Bool? = nil) {
        self.live = live
        self.cache = cache
    }
}

public struct WebOptions: Codable, Sendable, Hashable {
    /// Fixed part of the query added to the page URL.
    public var query: String?
    /// Whether the page may reach the network. Off by default.
    public var allowNetwork: Bool?
    /// Whether to send parameters as `key=value` in the query (as Rezmason/matrix expects).
    public var paramsAsQuery: Bool?
    /// Whether the page gets the cursor (`scenka:pointer` events, Shadertoy's iMouse).
    public var pointer: Bool?
}

public struct GlyphAtlasOptions: Codable, Sendable, Hashable {
    /// The parameter (choice) that selects the glyph set.
    public var setParam: String?
    /// The parameter (text) with custom glyphs; non-empty overrides the set.
    public var customParam: String?
    public var font: String?
    /// Glyph cell width relative to its height.
    public var cellAspect: Double?
}

public struct BloomOptions: Codable, Sendable, Hashable {
    /// The parameter that holds the bloom strength (0 turns bloom off).
    public var strengthParam: String?
    public var strength: Double?
    /// Blur radius in pixels of the reduced texture.
    public var sigma: Double?
    /// How many times smaller the bloom texture is (default 4).
    public var downsample: Int?
}

public struct MetalOptions: Codable, Sendable, Hashable {
    public var glyphAtlas: GlyphAtlasOptions?
    public var bloom: BloomOptions?
}

public struct SceneManifest: Codable, Sendable, Hashable {
    public var schema: Int?
    public var id: String
    public var title: String
    public var kind: SceneKind
    /// Entry file relative to the scene folder (`matrix.metal`, `web/index.html`, `video.mov`).
    public var entry: String?
    /// For `stream`: the stream page URL (YouTube) or a direct `.m3u8` address.
    public var url: String?
    public var stream: StreamOptions?
    public var thumbnail: String?
    public var tags: [String]?
    public var fit: SceneFit?
    public var fps: Int?
    /// Fraction of the screen's native resolution the scene renders at (Metal).
    public var renderScale: Double?
    public var audio: Bool?
    public var params: [SceneParam]?
    public var presets: [ScenePreset]?
    public var defaultPreset: String?
    public var web: WebOptions?
    public var metal: MetalOptions?
    public var source: SceneSource?
    public var credits: String?
}

extension SceneManifest {
    /// A live broadcast, as opposed to an ordinary video played from the network.
    public var isLiveStream: Bool { kind == .stream && (stream?.live ?? true) }
}

/// A loaded scene: its manifest plus the folder it lives in.
public struct ScenePackage: Identifiable, Sendable {
    public let manifest: SceneManifest
    public let folder: URL
    public let isBundled: Bool

    public init(manifest: SceneManifest, folder: URL, isBundled: Bool) {
        self.manifest = manifest
        self.folder = folder
        self.isBundled = isBundled
    }

    public var id: String { manifest.id }
    public var title: String { manifest.title }
    public var presets: [ScenePreset] { manifest.presets ?? [] }
    public var defaultPresetID: String? { manifest.defaultPreset ?? presets.first?.id }

    public func url(for relativePath: String) -> URL {
        folder.appendingPathComponent(relativePath)
    }

    public var entryURL: URL? { manifest.entry.map { url(for: $0) } }

    public func preset(_ id: String?) -> ScenePreset? {
        guard let id else { return nil }
        return presets.first { $0.id == id }
    }

    /// Parameter defaults, overridden by the preset, then by the user's changes.
    public func resolvedValues(presetID: String?, overrides: [String: ParamValue]?) -> [String: ParamValue] {
        var values: [String: ParamValue] = [:]
        for param in manifest.params ?? [] {
            if let d = param.default { values[param.key] = d }
        }
        values.merge(explicitValues(presetID: presetID, overrides: overrides)) { $1 }
        return values
    }

    /// Only what the preset and the user set explicitly, with no defaults. A web
    /// page then keeps its own defaults (e.g. each Matrix version has its own speed).
    public func explicitValues(presetID: String?, overrides: [String: ParamValue]?) -> [String: ParamValue] {
        var values: [String: ParamValue] = [:]
        if let presetValues = preset(presetID ?? defaultPresetID)?.values {
            values.merge(presetValues) { $1 }
        }
        if let overrides { values.merge(overrides) { $1 } }
        return values
    }
}
