import Foundation

/// Runs a command-line tool and reports its output line by line.
public enum ProcessRunner {
    public struct Output: Sendable {
        public let status: Int32
        public let stdout: String
        /// The last lines of stderr, for error messages.
        public let stderrTail: String
    }

    /// Runs `executable`. `onLine` gets every line as it arrives (`true` for
    /// stderr). Cancelling the task stops the process.
    public static func run(
        _ executable: URL,
        _ arguments: [String],
        captureStdout: Bool = true,
        onLine: (@Sendable (String, Bool) -> Void)? = nil
    ) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ExternalTools.childEnvironment
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let collector = OutputCollector(captureStdout: captureStdout, onLine: onLine)
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            collector.append(handle.availableData, isError: false)
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            collector.append(handle.availableData, isError: true)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, Error>) in
                process.terminationHandler = { finished in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    collector.append(outPipe.fileHandleForReading.readDataToEndOfFile(), isError: false)
                    collector.append(errPipe.fileHandleForReading.readDataToEndOfFile(), isError: true)
                    collector.flush()
                    continuation.resume(returning: collector.output(status: finished.terminationStatus))
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
                let pid = process.processIdentifier
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
            }
        }
    }
}

/// Collects output from the reader threads and splits it into lines.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let captureStdout: Bool
    private let onLine: (@Sendable (String, Bool) -> Void)?
    private var stdout = Data()
    private var pending = [Data(), Data()]
    private var errLines: [String] = []

    init(captureStdout: Bool, onLine: (@Sendable (String, Bool) -> Void)?) {
        self.captureStdout = captureStdout
        self.onLine = onLine
    }

    func append(_ data: Data, isError: Bool) {
        guard !data.isEmpty else { return }
        var lines: [String] = []
        lock.lock()
        if !isError && captureStdout { stdout.append(data) }
        let index = isError ? 1 : 0
        pending[index].append(data)
        // Lines end with \n or \r (progress bars redraw with \r).
        while let cut = pending[index].firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = pending[index][pending[index].startIndex..<cut]
            pending[index].removeSubrange(pending[index].startIndex...cut)
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                lines.append(line)
                if isError { remember(line) }
            }
        }
        lock.unlock()
        for line in lines { onLine?(line, isError) }
    }

    func flush() {
        var lines: [(String, Bool)] = []
        lock.lock()
        for index in 0..<2 where !pending[index].isEmpty {
            if let line = String(data: pending[index], encoding: .utf8), !line.isEmpty {
                lines.append((line, index == 1))
                if index == 1 { remember(line) }
            }
            pending[index].removeAll()
        }
        lock.unlock()
        for (line, isError) in lines { onLine?(line, isError) }
    }

    private func remember(_ line: String) {
        errLines.append(line)
        if errLines.count > 40 { errLines.removeFirst(errLines.count - 40) }
    }

    func output(status: Int32) -> ProcessRunner.Output {
        lock.lock()
        defer { lock.unlock() }
        return ProcessRunner.Output(
            status: status,
            stdout: String(data: stdout, encoding: .utf8) ?? "",
            stderrTail: errLines.joined(separator: "\n")
        )
    }
}
