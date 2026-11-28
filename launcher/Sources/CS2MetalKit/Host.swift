import Foundation

/// The host program's own commands, which the app runs before a start: the
/// integrity baseline and the guest shims. Either host can run them; the
/// native one needs no Rosetta, so it is preferred.
public struct HostTools: Sendable {
    public let bundle: BundledFiles
    public let layout: Layout
    public let steam: SteamPaths

    public init(bundle: BundledFiles, layout: Layout, steam: SteamPaths = SteamPaths()) {
        self.bundle = bundle
        self.layout = layout
        self.steam = steam
    }

    public var program: URL? {
        let engines = bundle.engines
        let rosetta = SystemCheck.rosettaInstalled
        let order: [Engine] = [.native, .rosetta]
        return order.first { engines.contains($0) && ($0 == .native || rosetta) }.map(bundle.hostProgram)
    }

    /// Hashes every file of the installation into the baseline the host
    /// verifies before each start. Reports the gigabytes hashed so far.
    public func recordBaseline(hashed: (@Sendable (Double) -> Void)? = nil) async throws {
        guard let program else { throw SetupError.hostMissing(.native) }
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
        guard let program else { throw SetupError.hostMissing(.native) }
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

extension String {
    func lastLines(_ count: Int) -> String {
        components(separatedBy: .newlines).filter { !$0.isEmpty }.suffix(count).joined(separator: "\n")
    }
}
