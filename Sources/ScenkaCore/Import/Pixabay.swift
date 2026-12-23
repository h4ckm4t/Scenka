import Foundation

/// Free stock videos from Pixabay's API (https://pixabay.com/api/docs/), with
/// the user's own free key. Pixabay asks that search results are cached for
/// 24 hours, that the app shows where the videos come from, and that there are
/// no automated mass downloads: Scenka searches only when the user does and
/// downloads only the video the user picks.
public enum Pixabay {
    public static let sourceType = "pixabay"
    public static let license = "Pixabay Content License (za darmo, bez podawania autora)"
    public static let licenseURL = URL(string: "https://pixabay.com/service/license-summary/")!
    /// The key is shown there after logging in (the `key` parameter).
    public static let keyPage = URL(string: "https://pixabay.com/api/docs/")!
    public static let home = URL(string: "https://pixabay.com/videos/")!
    public static let maxDownloadBytes: Int64 = 2 << 30
    static let perPage = 48

    // MARK: Answers

    public struct Rendition: Codable, Sendable, Hashable {
        public var url: String
        public var width: Int
        public var height: Int
        /// Approximate, in bytes; 0 when Pixabay has no such version.
        public var size: Int64
        public var thumbnail: String?

        public var isAvailable: Bool { !url.isEmpty }
    }

    public struct Renditions: Codable, Sendable, Hashable {
        public var large: Rendition?
        public var medium: Rendition?
        public var small: Rendition?
        public var tiny: Rendition?
    }

    public struct Video: Codable, Sendable, Hashable, Identifiable {
        public var id: Int
        public var pageURL: String
        public var tags: String
        public var duration: Int
        public var videos: Renditions
        public var downloads: Int?
        public var user: String?

        /// 4K ("large", usually 3840×2160) or, when there is none, 1080p ("medium").
        public var best: Rendition? {
            [videos.large, videos.medium].compactMap { $0 }.first(where: \.isAvailable)
        }

        /// A small version for the preview on hover.
        public var preview: Rendition? {
            [videos.tiny, videos.small].compactMap { $0 }.first(where: \.isAvailable)
        }

        public var thumbnailURL: URL? {
            [videos.medium?.thumbnail, videos.small?.thumbnail, videos.tiny?.thumbnail, videos.large?.thumbnail]
                .compactMap { $0 }.compactMap(URL.init(string:)).first(where: Pixabay.isPixabayURL)
        }

        /// Pixabay videos have tags, not titles: "Morze, fale, plaża".
        public var title: String {
            let words = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let first = words.first else { return "Film z Pixabay" }
            let text = ([first.prefix(1).uppercased() + first.dropFirst()] + words.dropFirst().prefix(2)).joined(separator: ", ")
            return String(text.prefix(80))
        }

        public var source: SceneSource {
            SceneSource(type: Pixabay.sourceType, url: pageURL, title: title, author: user, license: Pixabay.license)
        }
    }

    public struct Page: Codable, Sendable {
        public var total: Int
        public var totalHits: Int
        public var hits: [Video]
    }

    // MARK: Questions

    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case all = ""
        case backgrounds, nature, places, travel, animals, science, buildings, transportation, computer, music, feelings

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .all: return "Wszystkie"
            case .backgrounds: return "Tła"
            case .nature: return "Przyroda"
            case .places: return "Miejsca"
            case .travel: return "Podróże"
            case .animals: return "Zwierzęta"
            case .science: return "Nauka i kosmos"
            case .buildings: return "Budynki"
            case .transportation: return "Transport"
            case .computer: return "Technika"
            case .music: return "Muzyka"
            case .feelings: return "Nastroje"
            }
        }
    }

    public enum Order: String, CaseIterable, Sendable {
        case popular, latest
        public var title: String { self == .popular ? "Popularne" : "Najnowsze" }
    }

    public struct Query: Hashable, Sendable {
        public var text: String
        public var category: Category
        public var order: Order
        public var page: Int

        public init(text: String = "", category: Category = .all, order: Order = .popular, page: Int = 1) {
            self.text = text
            self.category = category
            self.order = order
            self.page = page
        }

        /// No words and no category: Pixabay editors' picks.
        public var isEditorsChoice: Bool { trimmedText.isEmpty && category == .all }

        var trimmedText: String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)) }

        var items: [URLQueryItem] {
            var items = [
                URLQueryItem(name: "lang", value: "pl"),
                URLQueryItem(name: "safesearch", value: "true"),
                URLQueryItem(name: "min_width", value: "1920"),
                URLQueryItem(name: "order", value: order.rawValue),
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "per_page", value: String(Pixabay.perPage)),
            ]
            if !trimmedText.isEmpty { items.append(URLQueryItem(name: "q", value: trimmedText)) }
            if category != .all { items.append(URLQueryItem(name: "category", value: category.rawValue)) }
            if isEditorsChoice { items.append(URLQueryItem(name: "editors_choice", value: "true")) }
            return items
        }
    }

    public enum Failure: LocalizedError {
        case missingKey
        case invalidKey
        case rateLimited(Int?)
        case server(Int, String)
        case badAnswer

        public var errorDescription: String? {
            switch self {
            case .missingKey:
                return "Brak klucza API Pixabay."
            case .invalidKey:
                return "Pixabay nie przyjął klucza API. Sprawdź go na pixabay.com/api/docs (po zalogowaniu)."
            case .rateLimited(let seconds):
                return "Za dużo wyszukiwań naraz (limit Pixabay: 100 na minutę). Spróbuj za \(seconds ?? 60) s."
            case .server(let status, let text):
                return "Pixabay odpowiedział błędem \(status)\(text.isEmpty ? "" : ": \(text)")."
            case .badAnswer:
                return "Pixabay odpowiedział czymś, czego Scenka nie rozumie."
            }
        }
    }

    // MARK: Requests

    /// Keys look like `12345678-0123456789abcdef0123456789a`.
    public static func isPlausibleKey(_ key: String) -> Bool {
        (8...80).contains(key.count) && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Pixabay's own https servers (pixabay.com, cdn.pixabay.com…).
    public static func isPixabayURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "pixabay.com" || host.hasSuffix(".pixabay.com")
    }

    /// One page of results: from the 24-hour cache, or from the API.
    public static func search(_ query: Query, key: String) async throws -> Page {
        let cacheFile = Paths.pixabay.appendingPathComponent(cacheName(query) + ".json")
        cleanCache()
        if let data = try? Data(contentsOf: cacheFile), let page = try? JSONDecoder().decode(Page.self, from: data) {
            return page
        }
        guard !key.isEmpty else { throw Failure.missingKey }
        var components = URLComponents(string: "https://pixabay.com/api/videos/")!
        components.queryItems = [URLQueryItem(name: "key", value: key)] + query.items
        guard let url = components.url else { throw Failure.badAnswer }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200:
            break
        case 429:
            let reset = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Int.init)
            throw Failure.rateLimited(reset)
        default:
            let text = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if status == 400 && text.lowercased().contains("key") { throw Failure.invalidKey }
            throw Failure.server(status, text)
        }
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else { throw Failure.badAnswer }
        try? FileManager.default.createDirectory(at: Paths.pixabay, withIntermediateDirectories: true)
        try? JSONEncoder().encode(page).write(to: cacheFile, options: .atomic)
        return page
    }

    /// Downloads the chosen version to a new folder in Cache/Downloads.
    public static func download(_ video: Video, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL {
        guard let rendition = video.best, let url = URL(string: rendition.url), isPixabayURL(url) else {
            throw Failure.badAnswer
        }
        let file = try FileDownload.newFolder().appendingPathComponent("\(video.id).mp4")
        do {
            return try await FileDownload.fetch(url, to: file, maxBytes: maxDownloadBytes,
                                                allowedHost: { isPixabayURL($0) }, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }
    }

    /// Cached answers are named after the question (never the key).
    static func cacheName(_ query: Query) -> String {
        let text = query.items.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 36)
    }

    /// Answers older than 24 hours go.
    static func cleanCache() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Paths.pixabay, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(date) > 24 * 3600 { try? fm.removeItem(at: file) }
        }
    }
}
