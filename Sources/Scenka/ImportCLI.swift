import AppKit
import ScenkaCore

/// `Scenka --import <link or file> [--from 1:23] [--to 2:05] [--fit fill|blur]
/// [--anchor-y 0.5] [--no-loop] [--title "…"] [--set]`
/// `Scenka --import <link> --stream [--no-cache]`: the whole video, played from
/// the network in a loop (and copied to disk in the background unless `--no-cache`).
///
/// Imports without opening any window, for scripts and tests. The running
/// app notices the new scene folder by itself; `--set` also switches to it.
enum ImportCLI {
    static func runIfRequested() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let index = args.firstIndex(of: "--import") else { return }
        guard index + 1 < args.count else { fail("Podaj link albo plik po --import") }
        let target = args[index + 1]

        func value(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        var options = ImportOptions()
        if let text = value("--from") {
            guard let t = TimeCode.parse(text) else { fail("Zły czas: \(text)") }
            options.start = t
        }
        if let text = value("--to") {
            guard let t = TimeCode.parse(text) else { fail("Zły czas: \(text)") }
            options.end = t
        }
        if let fit = value("--fit") {
            options.fit.mode = fit.hasPrefix("blur") || fit == "fitBlur" ? .fitBlur : .fill
        }
        if let y = value("--anchor-y").flatMap(Double.init) { options.fit.anchorY = min(1, max(0, y)) }
        if args.contains("--no-loop") { options.crossfade = 0 }
        options.title = value("--title")
        let switchTo = args.contains("--set")
        let whole = args.contains("--stream")
        let cache = !args.contains("--no-cache")

        Paths.ensureDirectories()
        let importer = VideoImporter()
        let done = DispatchSemaphore(value: 0)
        let printer = ProgressPrinter()
        Task.detached {
            do {
                let folder: URL
                if FileManager.default.fileExists(atPath: target) {
                    folder = try await importer.importFile(URL(fileURLWithPath: target), options: options) { printer.show($0) }
                } else {
                    printer.show(.checking)
                    let info = try await importer.probe(target)
                    print("Film: \(info.title) · \(info.duration.map(TimeCode.format) ?? "na żywo") · \(info.width ?? 0)×\(info.height ?? 0)")
                    if info.isLive || whole {
                        folder = try await importer.addStream(info, fit: options.fit, title: options.title,
                                                              live: info.isLive, cache: cache)
                    } else {
                        folder = try await importer.importVideo(info, options: options) { printer.show($0) }
                    }
                }
                print("\nGotowe: \(folder.path)")
                if switchTo {
                    let id = folder.lastPathComponent
                    if let url = URL(string: "scenka://set?id=\(id)") {
                        let config = NSWorkspace.OpenConfiguration()
                        config.activates = false
                        _ = try? await NSWorkspace.shared.open(url, configuration: config)
                    }
                }
                done.signal()
            } catch {
                print("\nBłąd: \(error.localizedDescription)")
                exit(1)
            }
        }
        done.wait()
        exit(0)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(2)
    }
}

/// Prints progress on one line, at most once per percent.
private final class ProgressPrinter: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ""

    func show(_ stage: ImportStage) {
        lock.lock()
        defer { lock.unlock() }
        let text = stage.label
        guard text != last else { return }
        last = text
        print("\r\(text)", terminator: "")
        fflush(stdout)
    }
}
