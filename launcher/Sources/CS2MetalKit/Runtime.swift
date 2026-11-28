import Foundation

/// The C++ runtime the game was built against: two libraries of the Steam
/// Linux Runtime 3.0 ("sniper"), from Valve's public archive, checked against
/// the checksums published beside it (as install.sh does).
public struct SteamRuntime: Sendable {
    public let layout: Layout

    public static let base = URL(string: "https://repo.steampowered.com/steamrt3/images/latest-public-stable/")!
    public static let archiveName = "com.valvesoftware.SteamRuntime.Platform-amd64,i386-sniper-runtime.tar.gz"

    public init(layout: Layout) {
        self.layout = layout
    }

    public var isInstalled: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: layout.runtimeLibraries.appendingPathComponent("libstdc++.so.6").path)
            && fm.fileExists(atPath: layout.runtimeLibraries.appendingPathComponent("libgcc_s.so.1").path)
    }

    public func install(progress: Downloader.Progress? = nil) async throws {
        let directory = layout.runtime
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let archive = directory.appendingPathComponent(Self.archiveName)
        let sums = String(decoding: try await Downloader.fetch(Self.base.appendingPathComponent("SHA256SUMS")), as: UTF8.self)
        guard let expected = Checksum.expected(in: sums, for: Self.archiveName) else { throw SetupError.runtimeChecksum }
        try await Downloader.download(Self.base.appendingPathComponent(Self.archiveName), to: archive, progress: progress)
        defer { try? FileManager.default.removeItem(at: archive) }
        guard try Checksum.sha256(of: archive) == expected else { throw SetupError.runtimeChecksum }
        try await ProcessRunner.check(URL(fileURLWithPath: "/usr/bin/tar"), [
            "-xzf", archive.path,
            "--include", "*/x86_64-linux-gnu/libstdc++.so.6*",
            "--include", "*/x86_64-linux-gnu/libgcc_s.so.1",
        ], directory: directory)
        guard isInstalled else { throw SetupError.runtimeMissing }
    }
}

/// What is set up of the game, from the files on disk.
public struct Installation: Sendable, Equatable {
    public var steamcmd: Bool
    public var game: Bool
    public var runtime: Bool
    public var baseline: Bool
    public var build: String?

    public init(layout: Layout) {
        let fm = FileManager.default
        steamcmd = SteamCMD(directory: layout.steamcmd).isInstalled
        game = fm.fileExists(atPath: layout.gameProgram.path) && GameBuild.installed(manifest: layout.appManifest) != nil
        runtime = SteamRuntime(layout: layout).isInstalled
        baseline = fm.fileExists(atPath: layout.baseline.path)
        build = GameBuild.installed(manifest: layout.appManifest)
    }

    public var isReady: Bool { steamcmd && game && runtime && baseline }
}
