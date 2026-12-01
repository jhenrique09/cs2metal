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
