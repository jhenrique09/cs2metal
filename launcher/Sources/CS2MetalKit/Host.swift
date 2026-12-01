import Foundation

/// The host program's own commands, which the app runs before a start: the
/// integrity baseline and the guest shims.
public struct HostTools: Sendable {
    public let bundle: BundledFiles
    public let layout: Layout
    public let steam: SteamPaths

    public init(bundle: BundledFiles, layout: Layout, steam: SteamPaths = SteamPaths()) {
        self.bundle = bundle
        self.layout = layout
        self.steam = steam
    }

    public var program: URL? { bundle.hasHost ? bundle.hostProgram : nil }

    /// Hashes every file of the installation into the baseline the host
    /// verifies before each start. Reports the gigabytes hashed so far.
    public func recordBaseline(hashed: (@Sendable (Double) -> Void)? = nil) async throws {
        guard let program else { throw SetupError.hostMissing }
        try FileManager.default.createDirectory(at: layout.baseline.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try await ProcessRunner.check(program, ["baseline", "record", layout.game.path,
                                                    "--output", layout.baseline.path, "--force"]) { line in
                if let match = line.firstMatch(of: /cs2metal: ([0-9.]+) GB hashed/), let gb = Double(match.1) {
                    hashed?(gb)
                }
            }
        } catch let failure as ProcessRunner.Failure {
            throw SetupError.host(failure.output.lastLines(3))
        }
    }

    /// Writes the guest shims for the game's SDL and this Mac's Steam client.
    /// Cheap enough to do before every start, so a game or Steam update that
    /// changes either library never needs a rebuild.
    public func makeShims() async throws {
        guard let program else { throw SetupError.hostMissing }
        try FileManager.default.createDirectory(at: layout.shims, withIntermediateDirectories: true)
        do {
            try await ProcessRunner.check(program, ["shims", "--game-dir", layout.game.path,
                                                    "--steamclient", steam.clientLibrary.path,
                                                    "--out", layout.shims.path])
        } catch let failure as ProcessRunner.Failure {
            throw SetupError.host(failure.output.lastLines(3))
        }
    }
}

/// What preparing the shader cache came to.
public enum ShaderPreparation: Equatable, Sendable {
    /// Metal's cache holds the record, or there is nothing recorded yet.
    case ready
    /// The record was replayed: so many pipelines.
    case replayed(Int)
    /// The game holds the record (it is running); nothing was done.
    case busy
    /// This app carries no Fossilize.
    case unavailable
}

extension HostTools {
    /// Merges what the last sessions recorded into the pipeline record, then
    /// replays the record into Metal's shader cache when that cannot be trusted
    /// (another driver, another macOS, an emptied cache;
    /// docs/SHADER_CACHE_DECISION.md). Reports pipelines done and the total as
    /// they come. Cancelling stops the replay; what it compiled so far stays in
    /// Metal's cache, and the next start replays again.
    public func prepareShaders(progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> ShaderPreparation {
        guard let program, bundle.hasShaderCache else { return .unavailable }
        try FileManager.default.createDirectory(at: layout.pipelines, withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("DYLD_") && !key.hasPrefix("VK_")
        }
        environment["VK_DRIVER_FILES"] = bundle.icd.path
        environment["CS2METAL_VULKAN_LOADER"] = bundle.vulkanLoader.path
        let counter = ReplayCounter()
        let result = try await ProcessRunner.run(program, ["shaders", "prepare", "--record", layout.pipelines.path],
                                                 environment: environment) { line in
            guard let (done, total) = HostTools.parseShaderProgress(line) else { return }
            counter.set(done)
            progress?(done, total)
        }
        switch result.status {
        case 0: return counter.done > 0 ? .replayed(counter.done) : .ready
        case 3: return .busy
        default: throw SetupError.host(result.output.lastLines(3))
        }
    }

    /// What `cs2metal shaders status` says: whether the record is empty,
    /// ready, or to be replayed, and why. Nil where it cannot be asked.
    public func shaderStatus() async -> String? {
        guard let program, bundle.hasShaderCache else { return nil }
        var environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("DYLD_") && !key.hasPrefix("VK_")
        }
        environment["VK_DRIVER_FILES"] = bundle.icd.path
        guard let result = try? await ProcessRunner.run(program, ["shaders", "status", "--record", layout.pipelines.path],
                                                        environment: environment),
              result.status == 0,
              let line = result.output.components(separatedBy: .newlines).last(where: { $0.hasPrefix("{") }),
              let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let state = json["state"] as? String else { return nil }
        let reason = (json["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let parts = json["parts"] as? Int ?? 0
        return [state, reason, parts > 0 ? "\(parts) part(s) to merge" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// The record's size on disk.
    public static func recordSize(_ layout: Layout) -> Int64 {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: layout.pipelines.path)) ?? []
        return names.filter { $0.hasSuffix(".foz") }.reduce(Int64(0)) { sum, name in
            let size = (try? FileManager.default.attributesOfItem(atPath: layout.pipelines.appendingPathComponent(name).path)[.size]
                as? Int64) ?? 0
            return sum + size
        }
    }

    /// The last summary of pipeline creations a session's log holds
    /// ("cs2metal: pipelines so far: ..."), without its prefix.
    public static func lastPipelineSummary(inLog log: URL) -> String? {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return nil }
        let prefix = "cs2metal: pipelines so far: "
        return text.components(separatedBy: .newlines).last { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    /// One "progress <done> <total>" line of `cs2metal shaders prepare`.
    public static func parseShaderProgress(_ line: String) -> (Int, Int)? {
        let words = line.split(separator: " ")
        guard words.count == 3, words[0] == "progress", let done = Int(words[1]), let total = Int(words[2]) else {
            return nil
        }
        return (done, total)
    }
}

private final class ReplayCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var done: Int { lock.withLock { value } }
    func set(_ done: Int) { lock.withLock { value = max(value, done) } }
}

extension String {
    func lastLines(_ count: Int) -> String {
        components(separatedBy: .newlines).filter { !$0.isEmpty }.suffix(count).joined(separator: "\n")
    }
}
