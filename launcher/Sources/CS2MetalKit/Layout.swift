import Foundation

/// Where everything outside the app lives: the same tree the scripts in the
/// repository use (tools/common.sh), so that an installation made by
/// install.sh is found and used as it is.
///
///     <home>/            ~/cs2-metal by default, CS2METAL_HOME, or chosen in the app
///       data/cs2-linux/              the Linux build of the game, from steamcmd
///       data/cs2-linux.overlay/      what the game writes
///       data/sniper/                 two libraries of the Steam Linux Runtime 3.0
///       data/steamcmd/               Valve's command-line downloader
///       data/baselines/cs2-linux.json  the integrity baseline
///       data/shims/                  the guest shims, generated before each start
///       data/first-launch            marks that the video preset was applied
///       data/launcher/               the app's own files (the shortcut icon)
///       logs/                        one log per start, and the game's console logs
public struct Layout: Sendable, Equatable {
    public let home: URL

    public init(home: URL) {
        self.home = home.standardizedFileURL
    }

    /// `CS2METAL_HOME` if set, else `~/cs2-metal`.
    public static func defaultHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["CS2METAL_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("cs2-metal", isDirectory: true)
    }

    public var data: URL { home.appendingPathComponent("data", isDirectory: true) }
    public var logs: URL { home.appendingPathComponent("logs", isDirectory: true) }
    public var game: URL { data.appendingPathComponent("cs2-linux", isDirectory: true) }
    public var overlay: URL { data.appendingPathComponent("cs2-linux.overlay", isDirectory: true) }
    public var runtime: URL { data.appendingPathComponent("sniper", isDirectory: true) }
    public var runtimeFiles: URL { runtime.appendingPathComponent("files", isDirectory: true) }
    public var runtimeLibraries: URL { runtimeFiles.appendingPathComponent("lib/x86_64-linux-gnu", isDirectory: true) }
    public var steamcmd: URL { data.appendingPathComponent("steamcmd", isDirectory: true) }
    public var baseline: URL { data.appendingPathComponent("baselines/cs2-linux.json") }
    public var shims: URL { data.appendingPathComponent("shims", isDirectory: true) }
    public var firstLaunch: URL { data.appendingPathComponent("first-launch") }
    public var launcherFiles: URL { data.appendingPathComponent("launcher", isDirectory: true) }

    /// The game's program, an x86-64 Linux executable.
    public var gameProgram: URL { game.appendingPathComponent("game/bin/linuxsteamrt64/cs2") }
    public var gameSDL: URL { game.appendingPathComponent("game/bin/linuxsteamrt64/libSDL3.so.0") }
    public var appManifest: URL { game.appendingPathComponent("steamapps/appmanifest_\(SteamApp.id).acf") }
    /// The game's own 512-pixel icon, converted on this Mac for the shortcut.
    public var gameIconBitmap: URL { game.appendingPathComponent("game/csgo/resource/game-icon.bmp") }
    /// The engine starts its console log again at every start.
    public var consoleLog: URL { overlay.appendingPathComponent("game/csgo/console.log") }
}

/// Counter-Strike 2 on Steam.
public enum SteamApp {
    public static let id = 730
    /// What the game takes on disk, rounded up, and what a fresh download needs
    /// free: the files and steamcmd's staging of the largest depot.
    public static let installedBytes: Int64 = 72_000_000_000
    public static let freeBytesForDownload: Int64 = 80_000_000_000
}

/// Steam for macOS, as installed for this user.
public struct SteamPaths: Sendable {
    public let root: URL

    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Steam", isDirectory: true)) {
        self.root = root
    }

    /// The client Steam.app downloads on its first start.
    public var client: URL { root.appendingPathComponent("Steam.AppBundle/Steam/Contents/MacOS", isDirectory: true) }
    public var clientLibrary: URL { client.appendingPathComponent("steamclient.dylib") }
    public var overlayRenderer: URL { client.appendingPathComponent("gameoverlayrenderer.dylib") }
    public var userdata: URL { root.appendingPathComponent("userdata", isDirectory: true) }
    public var connectionLog: URL { root.appendingPathComponent("logs/connection_log.txt") }
}

/// The files the app carries, laid out by tools/package-app.sh.
///
///     CS2 Metal.app/Contents/
///       Helpers/cs2metal.app            the Rosetta 2 host (x86-64)
///       Helpers/cs2metal-native.app     the native host (arm64, FEXCore)
///       Helpers/vulkaninfo              to read the graphics device's ids
///       Frameworks/SDL3.framework, libvulkan.1.dylib, libMoltenVK.dylib
///       Resources/guest/                the guest's C library (six libraries)
///       Resources/vulkan/icd.d/MoltenVK_icd.json
///       Resources/scripts/low-preset.sh
public struct BundledFiles: Sendable {
    public let contents: URL

    public init(app: URL) {
        contents = app.appendingPathComponent("Contents", isDirectory: true)
    }

    /// The app this program runs in, or the one `CS2METAL_APP` names (for
    /// running a development build against a packaged app's files).
    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> BundledFiles {
        if let app = environment["CS2METAL_APP"], !app.isEmpty {
            return BundledFiles(app: URL(fileURLWithPath: app, isDirectory: true))
        }
        return BundledFiles(app: Bundle.main.bundleURL)
    }

    public var helpers: URL { contents.appendingPathComponent("Helpers", isDirectory: true) }
    public var frameworks: URL { contents.appendingPathComponent("Frameworks", isDirectory: true) }
    public var resources: URL { contents.appendingPathComponent("Resources", isDirectory: true) }

    public func hostApp(_ engine: Engine) -> URL {
        helpers.appendingPathComponent(engine == .native ? "cs2metal-native.app" : "cs2metal.app", isDirectory: true)
    }

    public func hostProgram(_ engine: Engine) -> URL {
        hostApp(engine).appendingPathComponent("Contents/MacOS/cs2metal")
    }

    public var vulkaninfo: URL { helpers.appendingPathComponent("vulkaninfo") }
    public var guest: URL { resources.appendingPathComponent("guest", isDirectory: true) }
    public var sdl3: URL { frameworks.appendingPathComponent("SDL3.framework/SDL3") }
    public var vulkanLoader: URL { frameworks.appendingPathComponent("libvulkan.1.dylib") }
    public var icd: URL { resources.appendingPathComponent("vulkan/icd.d/MoltenVK_icd.json") }
    public var lowPreset: URL { resources.appendingPathComponent("scripts/low-preset.sh") }

    /// The hosts this app carries: a build for testing may lack one.
    public var engines: [Engine] {
        Engine.allCases.filter { FileManager.default.isExecutableFile(atPath: hostProgram($0).path) }
    }
}

/// The two hosts that run the game's x86-64 code.
public enum Engine: String, CaseIterable, Sendable, Codable {
    /// The x86-64 host, under Rosetta 2: the one played online, with the Steam overlay.
    case rosetta
    /// The arm64 host with FEXCore: no Rosetta; offline and without the overlay
    /// for now (docs/NATIVE_HOST.md).
    case native

    public var bundleIdentifier: String {
        self == .native ? "local.cs2metal.native" : "local.cs2metal.host"
    }
}
