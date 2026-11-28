import CryptoKit
import Foundation

/// Downloads a file over HTTPS with progress, to a temporary file beside the
/// destination that is renamed once complete.
public final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public typealias Progress = @Sendable (_ received: Int64, _ expected: Int64?) -> Void

    private var continuation: CheckedContinuation<URL, Error>?
    private var progress: Progress?
    private var destination: URL?
    private let lock = NSLock()

    public static let userAgent = "cs2metal-launcher/\(AppVersion.current)"

    public static func download(_ url: URL, to destination: URL, progress: Progress? = nil) async throws {
        let downloader = Downloader()
        try await downloader.start(url, to: destination, progress: progress)
    }

    /// A small file, read into memory.
    public static func fetch(_ url: URL, accept: String? = nil) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPStatusError(url: url, status: http.statusCode)
        }
        return data
    }

    private func start(_ url: URL, to destination: URL, progress: Progress?) async throws {
        self.progress = progress
        self.destination = destination
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        let file: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                self.continuation = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        _ = file
    }

    private func resume(_ result: Result<URL, Error>) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: result)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress?(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let destination else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            resume(.failure(URLError(.badServerResponse, userInfo: ["status": http.statusCode])))
            return
        }
        do {
            let partial = destination.appendingPathExtension("part")
            try? FileManager.default.removeItem(at: partial)
            try FileManager.default.moveItem(at: location, to: partial)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: partial, to: destination)
            resume(.success(destination))
        } catch {
            resume(.failure(error))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { resume(.failure(error)) }
    }
}

/// A server's answer other than success.
public struct HTTPStatusError: Error, LocalizedError, Equatable {
    public let url: URL
    public let status: Int
    public var errorDescription: String? { "HTTP \(status) from \(url.host ?? url.absoluteString)" }
}

public enum Checksum {
    /// The SHA-256 of a file, read in pieces, in lowercase hexadecimal.
    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The checksum a `SHA256SUMS` file gives for a file name: lines of
    /// `<hex>  <name>` (or `<hex> *<name>`).
    public static func expected(in sums: String, for name: String) -> String? {
        for line in sums.components(separatedBy: .newlines) {
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " })
            guard parts.count == 2 else { continue }
            var file = parts[1].trimmingCharacters(in: .whitespaces)
            if file.hasPrefix("*") { file.removeFirst() }
            if file == name, parts[0].count == 64 { return parts[0].lowercased() }
        }
        return nil
    }
}
