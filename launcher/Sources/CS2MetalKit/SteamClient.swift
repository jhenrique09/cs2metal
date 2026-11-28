import AppKit
import Foundation

/// Steam for macOS, which the game talks to: it must be installed, signed in,
/// and running whenever the game plays. Nothing here signs in or reads
/// anything a sign-in leaves; whether Steam is online is read from the state
/// it writes in its connection log.
public struct SteamClient: Sendable {
    public static let bundleIdentifier = "com.valvesoftware.steam"
    /// The installer Valve offers on store.steampowered.com/about.
    public static let installer = URL(string: "https://cdn.fastly.steamstatic.com/client/installer/steam.dmg")!

    public let paths: SteamPaths

    public init(paths: SteamPaths = SteamPaths()) {
        self.paths = paths
    }

    public enum Status: Equatable, Sendable {
        /// No Steam.app.
        case notInstalled
        /// Steam.app is there, but has not yet downloaded its client (it does at
        /// its first start).
        case notSetUp
        /// The client is there and no account has signed in on this Mac yet.
        case noAccount
        /// An account has signed in here before.
        case ready
    }

    public var application: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleIdentifier)
            ?? ["/Applications/Steam.app", "~/Applications/Steam.app"]
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public var status: Status {
        if !FileManager.default.fileExists(atPath: paths.clientLibrary.path) {
            return application == nil ? .notInstalled : .notSetUp
        }
        return SteamShortcuts.accountDirectories(paths.userdata).isEmpty ? .noAccount : .ready
    }

    /// Whether Steam's client process runs (not only its bootstrapper).
    public var isRunning: Bool {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-f", "Steam.AppBundle/Steam/Contents/MacOS/steam_osx"]
        pgrep.standardOutput = FileHandle.nullDevice
        pgrep.standardError = FileHandle.nullDevice
        guard (try? pgrep.run()) != nil else { return false }
        pgrep.waitUntilExit()
        return pgrep.terminationStatus == 0
    }

    public enum Connection: Equatable, Sendable { case signedIn, signedOut, unknown }

    /// Whether the client is signed in right now, from the state at the head
    /// of the last state-bearing line of its connection log, such as
    /// `[2026-11-28 15:43:30] [Logged On, 4, 3] ...`.
    public var connection: Connection {
        guard let handle = try? FileHandle(forReadingFrom: paths.connectionLog) else { return .unknown }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        guard let data = try? handle.readToEnd() else { return .unknown }
        return Self.connection(log: String(decoding: data, as: UTF8.self))
    }

    public static func connection(log: String) -> Connection {
        for line in log.components(separatedBy: .newlines).reversed() {
            guard let match = line.firstMatch(of: /^\[[0-9-]+ [0-9:]+\] \[([A-Za-z ]+),/) else { continue }
            let state = match.1.lowercased()
            if state == "logged on" { return .signedIn }
            if state.contains("log") || state.contains("connect") { return .signedOut }
        }
        return .unknown
    }

    /// Opens Steam, as its icon would.
    public func open() {
        guard let application else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: application, configuration: configuration)
    }

    /// Asks Steam to quit, and waits for its client to end. True if it did.
    public func quit(timeout: TimeInterval = 60) async -> Bool {
        if !isRunning { return true }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier) {
            app.terminate()
        }
        if let url = URL(string: "steam://exit") {
            NSWorkspace.shared.open(url)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !isRunning { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return !isRunning
    }

    /// Downloads Valve's installer, copies Steam.app into Applications (the
    /// user's own if the shared folder is not writable), and opens it.
    public func install(progress: Downloader.Progress? = nil) async throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("cs2metal-steam-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let image = work.appendingPathComponent("steam.dmg")
        try await Downloader.download(Self.installer, to: image, progress: progress)
        let mount = work.appendingPathComponent("mount", isDirectory: true)
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        try await ProcessRunner.check(hdiutil, ["attach", image.path, "-nobrowse", "-readonly", "-noverify",
                                                "-mountpoint", mount.path])
        defer {
            let detach = Process()
            detach.executableURL = hdiutil
            detach.arguments = ["detach", mount.path, "-force"]
            detach.standardOutput = FileHandle.nullDevice
            detach.standardError = FileHandle.nullDevice
            try? detach.run()
            detach.waitUntilExit()
        }
        let source = mount.appendingPathComponent("Steam.app")
        guard FileManager.default.fileExists(atPath: source.path) else { throw SetupError.steamNotInstalled }
        let shared = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let folder = FileManager.default.isWritableFile(atPath: shared.path) ? shared
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("Steam.app")
        if !FileManager.default.fileExists(atPath: target.path) {
            try await ProcessRunner.check(URL(fileURLWithPath: "/usr/bin/ditto"), [source.path, target.path])
        }
        let configuration = NSWorkspace.OpenConfiguration()
        _ = try await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
        return target
    }
}
