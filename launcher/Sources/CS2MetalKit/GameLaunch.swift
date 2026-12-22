import AppKit
import Foundation

/// Everything one start of the game needs, decided before the host starts.
public struct LaunchPlan: Sendable, Equatable {
    public var hostApp: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var log: URL
    public var online: Bool
    /// The game runs in the background: it is not brought forward.
    public var background: Bool

    public init(hostApp: URL, arguments: [String], environment: [String: String], log: URL, online: Bool,
                background: Bool = false) {
        self.hostApp = hostApp
        self.arguments = arguments
        self.environment = environment
        self.log = log
        self.online = online
        self.background = background
    }
}

public struct LaunchOptions: Sendable, Equatable {
    /// Online is the default, by the owner's decision of 27 November 2026
    /// (docs/ONLINE_DEFAULT_DECISION.md); offline passes -insecure, which keeps
    /// the game off servers secured by Valve Anti-Cheat.
    public var online: Bool
    /// More engine arguments, as the person types them.
    public var extraArguments: String
    /// Steam's overlay renderer, inserted into the host as Steam inserts it
    /// into a game it starts (Shift-Tab, and the pages the game opens in Steam).
    public var overlay: Bool
    public var intro: Bool
    /// A pipeline Metal must compile does not hold the frame: what it draws
    /// appears a few frames late, the first time (docs/ASYNC_PIPELINES_DECISION.md).
    public var asyncPipelines: Bool
    /// The game runs silent in a small window behind the others, without the
    /// focus, as the shader tour starts it (CS2METAL_BACKGROUND).
    public var background: Bool

    public init(online: Bool = true, extraArguments: String = "", overlay: Bool = true, intro: Bool = false,
                asyncPipelines: Bool = true, background: Bool = false) {
        self.online = online
        self.extraArguments = extraArguments
        self.overlay = overlay
        self.intro = intro
        self.asyncPipelines = asyncPipelines
        self.background = background
    }
}

public enum GameLauncher {
    /// The plan run.sh would follow, for the files of this app.
    public static func plan(bundle: BundledFiles, layout: Layout, steam: SteamPaths, options: LaunchOptions,
                            now: Date = Date(), base: [String: String] = ProcessInfo.processInfo.environment) -> LaunchPlan {
        let online = options.online
        var environment = base.filter { key, _ in
            !key.hasPrefix("DYLD_") && !key.hasPrefix("VK_") && key != "VULKAN_SDK" && !key.hasPrefix("CS2METAL_APP")
        }
        environment["CS2METAL_SDL3"] = bundle.sdl3.path
        environment["CS2METAL_VULKAN_LOADER"] = bundle.vulkanLoader.path
        environment["VK_DRIVER_FILES"] = bundle.icd.path
        environment["CS2METAL_STEAMCLIENT"] = steam.clientLibrary.path
        if !options.intro { environment["CS2METAL_NO_INTRO"] = "1" }
        environment["CS2METAL_ASYNC_PIPELINES"] = options.asyncPipelines ? "1" : "0"
        if options.background { environment["CS2METAL_BACKGROUND"] = "1" }
        // The game records its pipelines, which the next start replays into
        // Metal's shader cache when that cannot be trusted (HostTools.prepareShaders).
        if bundle.hasShaderCache {
            environment["CS2METAL_PIPELINE_LAYER"] = bundle.pipelineLayer.path
            environment["CS2METAL_PIPELINE_CACHE"] = layout.pipelines.path
        }
        // The host keeps its translations of the game's code from one run to
        // the next (docs/TRANSLATION_CACHE_DECISION.md). A value the app was
        // started with stands, an empty one too: the host keeps none then.
        if environment["CS2METAL_TRANSLATIONS"] == nil {
            environment["CS2METAL_TRANSLATIONS"] = layout.translations.path
        }
        // The overlay renderer is a universal library, so its arm64 half loads
        // into the native host. It finds its game by these two variables.
        if options.overlay, FileManager.default.fileExists(atPath: steam.overlayRenderer.path) {
            environment["DYLD_INSERT_LIBRARIES"] = steam.overlayRenderer.path
            environment["SteamAppId"] = "\(SteamApp.id)"
            environment["SteamGameId"] = "\(SteamApp.id)"
        } else {
            environment["CS2METAL_NO_OVERLAY"] = "1"
        }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let log = layout.logs.appendingPathComponent("cs2-\(stamp.string(from: now)).log")
        environment["CS2METAL_LOG"] = log.path

        var arguments = [
            "run",
            "--game-dir", layout.game.path,
            "--runtime-dir", layout.runtimeFiles.path,
            "--glibc", bundle.guest.path,
            "--shims-dir", layout.shims.path,
            "--baseline", layout.baseline.path,
            "--overlay-dir", layout.overlay.path,
            "--",
        ]
        if !online { arguments.append("-insecure") }
        arguments += ["-condebug", "-nojoy"]
        arguments += splitArguments(options.extraArguments)
        return LaunchPlan(hostApp: bundle.hostApp, arguments: arguments,
                          environment: environment, log: log, online: online, background: options.background)
    }

    /// Splits typed launch options on spaces, keeping quoted parts together.
    public static func splitArguments(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character?
        var started = false
        for c in text {
            if let q = quote {
                if c == q { quote = nil } else { current.append(c) }
            } else if c == "\"" || c == "'" {
                quote = c
                started = true
            } else if c.isWhitespace {
                if started || !current.isEmpty { out.append(current) }
                current = ""
                started = false
            } else {
                current.append(c)
            }
        }
        if started || !current.isEmpty { out.append(current) }
        // The launcher's own options do not reach the engine, as in run.sh.
        return out.filter { !["-offline", "-online", "-native"].contains($0) }
    }

    /// Keeps the console log the last session left, named by when it ended:
    /// the engine starts it again at every start.
    public static func keepConsoleLog(layout: Layout) {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: layout.consoleLog.path),
              let modified = attributes[.modificationDate] as? Date else { return }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let kept = layout.logs.appendingPathComponent("console-\(stamp.string(from: modified)).log")
        try? fm.createDirectory(at: layout.logs, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: kept.path) { try? fm.copyItem(at: layout.consoleLog, to: kept) }
    }

    /// The first launch starts from the game's low video preset with CMAA2, as
    /// run.sh does (tools/low-preset.sh), and is then marked so that no later
    /// launch touches the video settings.
    public static func applyFirstLaunchPreset(bundle: BundledFiles, layout: Layout, steam: SteamPaths) async {
        guard !FileManager.default.fileExists(atPath: layout.firstLaunch.path) else { return }
        let ids = await deviceIDs(bundle: bundle)
        let result = try? await ProcessRunner.run(URL(fileURLWithPath: "/bin/bash"),
                                                  [bundle.lowPreset.path, steam.userdata.path] + (ids.map { [$0.vendor, $0.device] } ?? []))
        // Status 3: no settings file to change and none could be made; the game
        // makes one in this launch, and the next launch sets the preset in it.
        if result?.status != 3 {
            try? FileManager.default.createDirectory(at: layout.data, withIntermediateDirectories: true)
            try? Date().description.write(to: layout.firstLaunch, atomically: true, encoding: .utf8)
        }
    }

    /// The graphics device's vendor and device ids, in decimal, as the bundled
    /// vulkaninfo reports them for MoltenVK.
    public static func deviceIDs(bundle: BundledFiles) async -> (vendor: String, device: String)? {
        guard FileManager.default.isExecutableFile(atPath: bundle.vulkaninfo.path) else { return nil }
        var environment = ProcessInfo.processInfo.environment
        environment["VK_DRIVER_FILES"] = bundle.icd.path
        environment["DYLD_LIBRARY_PATH"] = bundle.frameworks.path
        guard let result = try? await ProcessRunner.run(bundle.vulkaninfo, ["--summary"], environment: environment) else {
            return nil
        }
        return parseDeviceIDs(result.output)
    }

    public static func parseDeviceIDs(_ summary: String) -> (vendor: String, device: String)? {
        var vendor: String?, device: String?
        for line in summary.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 3, parts[1] == "=" else { continue }
            if parts[0] == "vendorID", vendor == nil { vendor = String(parts[2]) }
            if parts[0] == "deviceID", device == nil { device = String(parts[2]) }
        }
        func decimal(_ hex: String?) -> String? {
            guard let hex, hex.hasPrefix("0x"), let v = UInt64(hex.dropFirst(2), radix: 16) else { return nil }
            return String(v)
        }
        guard let v = decimal(vendor), let d = decimal(device) else { return nil }
        return (v, d)
    }

    /// Starts the host through LaunchServices, so that macOS treats the game
    /// as an application of its own: in front, with Game Mode, and with the
    /// timers of an application in front (a child process of this app would
    /// share this app's standing instead).
    @MainActor
    public static func start(_ plan: LaunchPlan) async throws -> NSRunningApplication {
        try FileManager.default.createDirectory(at: plan.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = plan.arguments
        configuration.environment = plan.environment
        configuration.activates = !plan.background
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        return try await NSWorkspace.shared.openApplication(at: plan.hostApp, configuration: configuration)
    }

    /// The game's host if it runs, started by this app or otherwise; `hostApp`
    /// is the bundled host, whose identifier may be its own.
    @MainActor
    public static func runningGame(hostApp: URL? = nil) -> NSRunningApplication? {
        Host.bundleIdentifiers(hostApp: hostApp).lazy.compactMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).first
        }.first
    }
}
