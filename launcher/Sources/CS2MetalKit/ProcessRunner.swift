import Foundation

/// A program run to its end, its output read line by line as it comes.
public enum ProcessRunner {
    public struct Result: Sendable {
        public let status: Int32
        /// The last lines of standard output and standard error together, at most
        /// `keep` characters of them.
        public let output: String
    }

    public struct Failure: Error, CustomStringConvertible {
        public let program: String
        public let status: Int32
        public let output: String
        public var description: String { "\(program) exited with status \(status)" }
    }

    /// Runs `program` and calls `line` for each line it writes, on a background
    /// queue. A carriage return ends a line too, as progress reports use it.
    /// Cancelling the task sends SIGTERM, then SIGKILL after `grace` seconds,
    /// and the call throws `CancellationError` rather than the status the
    /// signal left (15 for SIGTERM), so that a stop asked for is not reported
    /// as a failure.
    public static func run(_ program: URL, _ arguments: [String], environment: [String: String]? = nil,
                           directory: URL? = nil, grace: TimeInterval = 10, keep: Int = 64_000,
                           line: (@Sendable (String) -> Void)? = nil) async throws -> Result {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let collector = LineCollector(keep: keep, line: line)

        // A cancellation may arrive before Process.run has published a running child.
        // Serialize that handoff so either launch observes cancellation or cancel sees the child.
        let launchLock = NSLock()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result, Error>) in
                let reader = pipe.fileHandleForReading
                reader.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty { handle.readabilityHandler = nil } else { collector.feed(data) }
                }
                process.terminationHandler = { finished in
                    reader.readabilityHandler = nil
                    if let rest = try? reader.readToEnd() { collector.feed(rest) }
                    collector.finish()
                    continuation.resume(returning: Result(status: finished.terminationStatus, output: collector.text))
                }
                do {
                    try launchLock.withLock {
                        try Task.checkCancellation()
                        try process.run()
                    }
                } catch {
                    process.terminationHandler = nil
                    reader.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            guard launchLock.withLock({ process.isRunning }) else { return }
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        try Task.checkCancellation()
        return result
    }

    /// As `run`, but a status other than 0 is an error.
    @discardableResult
    public static func check(_ program: URL, _ arguments: [String], environment: [String: String]? = nil,
                             directory: URL? = nil, line: (@Sendable (String) -> Void)? = nil) async throws -> Result {
        let result = try await run(program, arguments, environment: environment, directory: directory, line: line)
        guard result.status == 0 else {
            throw Failure(program: program.lastPathComponent, status: result.status, output: result.output)
        }
        return result
    }
}

/// Splits bytes into lines and keeps the tail of the text.
final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var tail = ""
    private let keep: Int
    private let line: (@Sendable (String) -> Void)?

    init(keep: Int, line: (@Sendable (String) -> Void)?) {
        self.keep = keep
        self.line = line
    }

    func feed(_ data: Data) {
        lock.lock()
        pending.append(data)
        var lines: [String] = []
        while let end = pending.firstIndex(where: { $0 == 0x0a || $0 == 0x0d }) {
            let text = String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
            pending.removeSubrange(pending.startIndex...end)
            if !text.isEmpty { lines.append(text) }
        }
        for text in lines { append(text) }
        lock.unlock()
        for text in lines { line?(text) }
    }

    func finish() {
        lock.lock()
        let text = String(decoding: pending, as: UTF8.self)
        pending.removeAll()
        if !text.isEmpty { append(text) }
        lock.unlock()
        if !text.isEmpty { line?(text) }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return tail
    }

    private func append(_ text: String) {
        tail += text + "\n"
        if tail.count > keep * 2 { tail = String(tail.suffix(keep)) }
    }
}
