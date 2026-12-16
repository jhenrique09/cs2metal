import Foundation

/// The libraries of the Steam Linux Runtime 3.0 ("sniper") the game loads and
/// neither its own directory nor the rebuilt glibc provides: the C++ runtime,
/// and what libtier0 and the game's font and video libraries link against.
/// They come from Valve's public archive, checked against the checksums
/// published beside it (as install.sh does).
public struct SteamRuntime: Sendable {
    public let layout: Layout

    public static let base = URL(string: "https://repo.steampowered.com/steamrt3/images/latest-public-stable/")!
    public static let archiveName = "com.valvesoftware.SteamRuntime.Platform-amd64,i386-sniper-runtime.tar.gz"

    /// Their sonames, the same list as tools/runtime-libraries.txt (a test
    /// compares them). An installation made before a library joined the list
    /// counts as not installed, so that setup downloads the runtime again.
    public static let libraries = [
        "libstdc++.so.6", "libgcc_s.so.1",
        "libX11.so.6", "libXau.so.6", "libXdmcp.so.6", "libXext.so.6",
        "libbsd.so.0", "libbz2.so.1.0", "libdatrie.so.1", "libdrm.so.2",
        "libexpat.so.1", "libffi.so.7", "libfribidi.so.0", "libglib-2.0.so.0",
        "libgobject-2.0.so.0", "libgraphite2.so.3", "libharfbuzz.so.0", "libmd.so.0",
        "libpcre.so.3", "libthai.so.0", "libuuid.so.1", "libva.so.2",
        "libvdpau.so.1", "libxcb.so.1", "libz.so.1",
    ]

    /// The one data file those libraries cannot do without: libthai's
    /// dictionary, in the runtime's `files` directory. The game's Pango ends the
    /// process on the first Thai text it lays out without it. The host tells
    /// libthai where it is (LIBTHAI_DICTDIR). install.sh names the same file (a
    /// test compares them).
    public static let thaiDictionary = "share/libthai/thbrk.tri"

    public init(layout: Layout) {
        self.layout = layout
    }

    /// The libraries the runtime lacks; a soname whose link has no target
    /// counts as missing.
    public var missingLibraries: [String] {
        Self.libraries.filter {
            !FileManager.default.fileExists(atPath: layout.runtimeLibraries.appendingPathComponent($0).path)
        }
    }

    public var isInstalled: Bool {
        missingLibraries.isEmpty
            && FileManager.default.fileExists(atPath: layout.runtimeFiles.appendingPathComponent(Self.thaiDictionary).path)
    }

    /// tar's --include patterns: each soname and the file its link names, and
    /// the Thai dictionary.
    static var extractPatterns: [String] {
        libraries.flatMap { ["--include", "*/x86_64-linux-gnu/\($0)*"] } + ["--include", "*/\(thaiDictionary)"]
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
        try await ProcessRunner.check(URL(fileURLWithPath: "/usr/bin/tar"),
                                      ["-xzf", archive.path] + Self.extractPatterns, directory: directory)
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
