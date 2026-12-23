import Foundation

/// One file over https into Cache/Downloads, with progress, a size limit and
/// redirects kept on allowed hosts. Used for videos picked from Pixabay.
public final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public enum Failure: LocalizedError {
        case tooLarge(Int64)
        case http(Int)
        case notAllowed(String)

        public var errorDescription: String? {
            switch self {
            case .tooLarge(let limit):
                return "Plik jest większy niż \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file))."
            case .http(let status):
                return "Serwer odpowiedział błędem \(status)."
            case .notAllowed(let host):
                return "Pobieranie przekierowało na nieznany serwer (\(host))."
            }
        }
    }

    private let destination: URL
    private let maxBytes: Int64
    private let allowedHost: @Sendable (URL) -> Bool
    private let progress: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?

    private init(destination: URL, maxBytes: Int64, allowedHost: @escaping @Sendable (URL) -> Bool,
                 progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.destination = destination
        self.maxBytes = maxBytes
        self.allowedHost = allowedHost
        self.progress = progress
    }

    /// Downloads `url` to `destination`; cancelling the calling task cancels the download.
    public static func fetch(_ url: URL, to destination: URL, maxBytes: Int64,
                             allowedHost: @escaping @Sendable (URL) -> Bool,
                             progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL {
        guard url.scheme?.lowercased() == "https", allowedHost(url) else { throw Failure.notAllowed(url.host ?? "?") }
        let download = FileDownload(destination: destination, maxBytes: maxBytes, allowedHost: allowedHost, progress: progress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.start(url, continuation)
            }
        } onCancel: {
            download.cancel()
        }
    }

    private func start(_ url: URL, _ continuation: CheckedContinuation<URL, Error>) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = session.downloadTask(with: url)
        lock.withLock {
            self.continuation = continuation
            self.session = session
            self.task = task
        }
        task.resume()
    }

    private func cancel() {
        let task = lock.withLock { self.task }
        task?.cancel()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<URL, Error>) {
        let (continuation, session) = lock.withLock { () -> (CheckedContinuation<URL, Error>?, URLSession?) in
            defer { self.continuation = nil; self.session = nil }
            return (self.continuation, self.session)
        }
        session?.finishTasksAndInvalidate()
        continuation?.resume(with: result)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes {
            downloadTask.cancel()
            finish(.failure(Failure.tooLarge(maxBytes)))
            return
        }
        progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            finish(.failure(Failure.http(status)))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme?.lowercased() == "https", allowedHost(url) else {
            completionHandler(nil)
            task.cancel()
            finish(.failure(Failure.notAllowed(request.url?.host ?? "?")))
            return
        }
        completionHandler(request)
    }
}

extension FileDownload {
    /// A new, empty folder for one download in Cache/Downloads.
    public static func newFolder() throws -> URL {
        let folder = Paths.downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Downloads that never made it into a scene (the import window was closed).
    public static func cleanOld(olderThan age: TimeInterval = 24 * 3600) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: Paths.downloads, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for folder in folders {
            let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(date) > age { try? fm.removeItem(at: folder) }
        }
    }
}
