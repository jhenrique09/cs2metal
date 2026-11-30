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
    public var isRunning: Bool { Self.processes().client != nil }

    /// Steam's two programs, by process: the bootstrapper, Steam.app's
    /// `steam_osx`, which checks, downloads and installs the client in
    /// Steam.AppBundle and then starts it, and that client. Steam's other
    /// processes (its web helpers, and the `ipcserver` launchd keeps running
    /// after Steam quits) are not counted.
    public struct Processes: Equatable, Sendable {
        public var bootstrapper: pid_t?
        public var client: pid_t?

        /// Neither program runs.
        public var closed: Bool { bootstrapper == nil && client == nil }
        /// The bootstrapper runs without the client: Steam is starting, or
        /// installing an update of its client, and must not be stopped.
        public var starting: Bool { bootstrapper != nil && client == nil }
    }

    static let clientSuffix = "/Steam.AppBundle/Steam/Contents/MacOS/steam_osx"
    static let bootstrapperSuffix = ".app/Contents/MacOS/steam_osx"

    /// Sorts processes, by the paths of their executables, into Steam's two.
    public static func processes(_ executables: [(pid: pid_t, path: String)]) -> Processes {
        var found = Processes()
        for (pid, path) in executables {
            if path.hasSuffix(clientSuffix) {
                found.client = found.client ?? pid
            } else if path.hasSuffix(bootstrapperSuffix) {
                found.bootstrapper = found.bootstrapper ?? pid
            }
        }
        return found
    }

    /// Steam's two programs as they run now.
    public static func processes() -> Processes {
        processes(runningExecutables(endingWith: "/steam_osx"))
    }

    /// The processes whose executable's path ends with `suffix`.
    static func runningExecutables(endingWith suffix: String) -> [(pid: pid_t, path: String)] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard filled > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(filled)).compactMap { pid in
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
            let path = String(cString: buffer)
            return path.hasSuffix(suffix) ? (pid, path) : nil
        }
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

    public enum QuitResult: Equatable, Sendable {
        /// Neither of Steam's programs runs any more.
        case closed
        /// The client was asked to quit and still runs.
        case stillRunning
        /// The bootstrapper kept running without the client: Steam was
        /// starting or installing an update, and was left alone.
        case updating
    }

    /// Asks Steam to quit as its Quit menu item would, and waits until neither
    /// of its programs runs.
    ///
    /// A bootstrapper running without the client may be writing the client's
    /// files, and stopping it there can leave a Steam that no longer starts, so
    /// it is waited for and never asked to quit. Nor is `steam://exit` opened: a
    /// URL sent while Steam is gone, or going, starts Steam to receive it. Quit
    /// can also start the bootstrapper, to install an update the client
    /// downloaded; that is waited for too, so Steam is opened again only when
    /// it is done.
    public func quit(timeout: TimeInterval = 60) async -> QuitResult {
        let deadline = Date().addingTimeInterval(timeout)
        var now = Self.processes()
        while now.starting {
            guard Date() < deadline else { return .updating }
            try? await Task.sleep(for: .milliseconds(500))
            now = Self.processes()
        }
        if now.client == nil { return .closed }
        // Quitting runs for a while after the client ends, when it installs an
        // update: the bootstrapper gets the longer of the two waits.
        let updateDeadline = deadline.addingTimeInterval(5 * 60)
        var asked = Date.distantPast
        while true {
            if let client = now.client {
                guard Date() < deadline else { return .stillRunning }
                // A client still starting up lets the request go by, so it is
                // asked again until it goes.
                if Date().timeIntervalSince(asked) >= 5 {
                    for app in NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier)
                    where app.processIdentifier == client {
                        app.terminate()
                    }
                    asked = Date()
                }
            } else if now.closed {
                return .closed
            } else if Date() >= updateDeadline {
                return .updating
            }
            try? await Task.sleep(for: .milliseconds(500))
            now = Self.processes()
        }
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
