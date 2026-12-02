import Foundation

/// What steamcmd reports while it works, from one line of its output.
public enum SteamCMDEvent: Equatable, Sendable {
    /// steamcmd updating itself, at its first start: a share done, if it says.
    case updatingItself(Double?)
    /// The app's update job: its state (downloading, verifying, ...), the share
    /// done, and the bytes done of the bytes to do.
    case state(SteamCMDState, fraction: Double, done: Int64, total: Int64)
    case success
    case failure(String)

    /// Reads one line. Lines that report nothing are nil.
    public static func parse(_ raw: String) -> SteamCMDEvent? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { return nil }
        // " Update state (0x61) downloading, progress: 45.67 (123 / 456)"
        if let match = line.firstMatch(of: /Update state \(0x([0-9a-fA-F]+)\) ([^,]+), progress: ([0-9.]+) \((\d+) \/ (\d+)\)/) {
            let code = Int(match.1, radix: 16) ?? 0
            let percent = Double(match.3) ?? 0
            return .state(SteamCMDState(code: code, name: String(match.2)), fraction: min(max(percent / 100, 0), 1),
                          done: Int64(match.4) ?? 0, total: Int64(match.5) ?? 0)
        }
        // "[ 12%] Downloading update (1,234 of 45,678 KB)..." / "[----] Extracting package..."
        if line.hasPrefix("["), let close = line.firstIndex(of: "]"), line.distance(from: line.startIndex, to: close) <= 6 {
            let tag = line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces)
            let rest = line[line.index(after: close)...].lowercased()
            if rest.contains("update") || rest.contains("package") || rest.contains("verif") || rest.contains("download") {
                if tag.hasSuffix("%"), let p = Double(tag.dropLast()) { return .updatingItself(p / 100) }
                return .updatingItself(nil)
            }
        }
        if line.hasPrefix("Success! App") { return .success }
        if line.hasPrefix("ERROR!") || line.hasPrefix("Error!") || line.hasPrefix("FAILED") {
            return .failure(line)
        }
        return nil
    }
}

/// The state an app's update job reports.
public struct SteamCMDState: Equatable, Sendable {
    public let code: Int
    public let name: String

    public enum Kind: Sendable { case preparing, downloading, verifying, committing, other }

    public var kind: Kind {
        let n = name.lowercased()
        if n.contains("download") { return .downloading }
        if n.contains("verif") { return .verifying }
        if n.contains("commit") || n.contains("staging") { return .committing }
        if n.contains("preallocat") || n.contains("reconfigur") || n.contains("validating") { return .preparing }
        return .other
    }
}

/// Valve's command-line Steam client, which downloads the Linux build of the
/// game onto this Mac. It signs in anonymously: the anonymous account holds a
/// licence for the game, so no password is ever involved.
public struct SteamCMD: Sendable {
    public let directory: URL
    /// Steam's content log (SteamPaths.contentLog), where steamcmd says why an
    /// update job ended; a failure quotes it.
    public let contentLog: URL?
    /// The installed build's manifests, put back into Steam's depotcache
    /// before a job and copied out after one that ended well.
    public let manifests: DepotManifests?

    public static let archive = URL(string: "https://steamcdn-a.akamaihd.net/client/installer/steamcmd_osx.tar.gz")!

    public init(directory: URL, contentLog: URL? = nil, manifests: DepotManifests? = nil) {
        self.directory = directory
        self.contentLog = contentLog
        self.manifests = manifests
    }

    public var script: URL { directory.appendingPathComponent("steamcmd.sh") }

    public var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: script.path) }

    /// Downloads and unpacks steamcmd. It updates itself at its first start.
    public func install(progress: Downloader.Progress? = nil) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let tarball = directory.appendingPathComponent("steamcmd_osx.tar.gz")
        try await Downloader.download(Self.archive, to: tarball, progress: progress)
        try await ProcessRunner.check(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", tarball.path, "-C", directory.path])
        try? fm.removeItem(at: tarball)
        guard isInstalled else { throw SetupError.steamcmdMissing }
    }

    /// The build Steam offers on the public branch, asked anonymously.
    public func offeredBuild() async throws -> String? {
        let result = try await run(["+login", "anonymous", "+app_info_update", "1",
                                    "+app_info_print", "\(SteamApp.id)", "+quit"])
        return GameBuild.offered(appInfo: result.output)
    }

    /// Downloads the game, or brings it up to date, and checks every file.
    /// steamcmd resumes an interrupted download where it stopped.
    public func installGame(into game: URL, login: String = "anonymous",
                            event: @escaping @Sendable (SteamCMDEvent) -> Void) async throws {
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        let appManifest = Self.appManifest(in: game)
        manifests?.restore(appManifest: appManifest)
        let started = Date()
        do {
            try await update(game, login: login, started: started, event: event)
        } catch let SetupError.steamcmd(message) {
            // Steam refused a manifest of the installed build, which the
            // depot cache and the app's copy both lack: steamcmd needs it only
            // because its record says that build is installed. Without the
            // record it checks every file against the current build instead,
            // keeping the ones that match (docs/DEPOT_MANIFESTS_DECISION.md).
            guard let aside = setAsideIfRefused(appManifest, since: started) else { throw SetupError.steamcmd(message) }
            do {
                try await update(game, login: login, started: Date(), event: event)
            } catch {
                let fm = FileManager.default
                if !fm.fileExists(atPath: appManifest.path) { try? fm.moveItem(at: aside, to: appManifest) }
                throw error
            }
        }
        manifests?.keep(appManifest: appManifest)
    }

    /// Moves steamcmd's record of the installed app out of the game folder,
    /// into the app's copy of the manifests, if Steam refused a manifest of
    /// the installed build since `since`. Where it went, or nil.
    func setAsideIfRefused(_ appManifest: URL, since: Date) -> URL? {
        guard let manifests, let contentLog, let text = SteamContentLog.tail(of: contentLog) else { return nil }
        let installed = Set(DepotManifests.installed(appManifest: appManifest))
        guard SteamContentLog.refusedManifests(in: text, since: since).contains(where: installed.contains) else { return nil }
        let fm = FileManager.default
        let aside = manifests.store.appendingPathComponent(appManifest.lastPathComponent + ".set-aside")
        do {
            try fm.createDirectory(at: manifests.store, withIntermediateDirectories: true)
            try? fm.removeItem(at: aside)
            try fm.moveItem(at: appManifest, to: aside)
            return aside
        } catch {
            return nil
        }
    }

    /// One steamcmd job: download or update, and check every file.
    private func update(_ game: URL, login: String, started: Date,
                        event: @escaping @Sendable (SteamCMDEvent) -> Void) async throws {
        let failures = FailureBox()
        let result = try await run([
            "+@ShutdownOnFailedCommand", "1", "+@NoPromptForPassword", "1",
            "+@sSteamCmdForcePlatformType", "linux", "+force_install_dir", game.path,
            "+login", login, "+app_update", "\(SteamApp.id)", "validate", "+quit",
        ], keep: 200_000) { line in
            guard let parsed = SteamCMDEvent.parse(line) else { return }
            if case let .failure(message) = parsed { failures.set(message) }
            event(parsed)
        }
        if let message = failures.message { throw SetupError.steamcmd(withReason(message, since: started)) }
        guard result.status == 0 else {
            throw SetupError.steamcmd(withReason("steamcmd exited with status \(result.status)", since: started))
        }
    }

    /// steamcmd's record of the app installed in `game`.
    static func appManifest(in game: URL) -> URL {
        game.appendingPathComponent("steamapps/appmanifest_\(SteamApp.id).acf")
    }

    /// The message with what Steam's content log says of this job, if it says
    /// anything steamcmd did not. When the job could not reach Steam's content
    /// servers, the servers' own lines follow: the game's line says only "No
    /// connection".
    func withReason(_ message: String, since: Date) -> String {
        guard let contentLog, let text = SteamContentLog.tail(of: contentLog),
              let reason = SteamContentLog.reason(in: text, since: since) else { return message }
        var result = "\(message) \(SteamCMDFailure.logMarker) \(reason)"
        if SteamCMDFailure.isContentServers(reason) {
            let servers = SteamContentLog.contentServers(in: text, since: since)
            if !servers.isEmpty { result += " \(SteamCMDFailure.serversMarker) " + servers.joined(separator: " | ") }
        }
        return result
    }

    /// Runs steamcmd under a pseudo-terminal (`script`), so that it reports
    /// progress as it goes rather than when its output buffer fills, from its
    /// own directory, without a terminal to read a password from.
    private func run(_ arguments: [String], keep: Int = 64_000,
                     line: (@Sendable (String) -> Void)? = nil) async throws -> ProcessRunner.Result {
        guard isInstalled else { throw SetupError.steamcmdMissing }
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "dumb"
        return try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/script"),
                                           ["-q", "/dev/null", script.path] + arguments,
                                           environment: environment, directory: directory, keep: keep, line: line)
    }
}

final class FailureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var first: String?
    func set(_ m: String) { lock.lock(); if first == nil { first = m }; lock.unlock() }
    var message: String? { lock.lock(); defer { lock.unlock() }; return first }
}

/// Errors of setting up and starting the game, worded for the person playing.
public enum SetupError: Error, Equatable, LocalizedError {
    case steamcmdMissing
    case steamcmd(String)
    case runtimeChecksum
    case runtimeMissing
    case hostMissing
    case host(String)
    case notEnoughSpace(needed: Int64, free: Int64)
    case steamNotInstalled
    case gameMissing
    case alreadyRunning

    public var errorDescription: String? {
        switch self {
        case .steamcmdMissing: return L("error.steamcmdMissing")
        case let .steamcmd(message): return L("error.steamcmd", SteamCMDFailure.explain(message))
        case .runtimeChecksum: return L("error.runtimeChecksum")
        case .runtimeMissing: return L("error.runtimeMissing")
        case .hostMissing: return L("error.hostMissing")
        case let .host(message): return L("error.host", message)
        case let .notEnoughSpace(needed, free):
            return L("error.notEnoughSpace", ByteFormat.string(needed), ByteFormat.string(free))
        case .steamNotInstalled: return L("error.steamNotInstalled")
        case .gameMissing: return L("error.gameMissing")
        case .alreadyRunning: return L("error.alreadyRunning")
        }
    }
}

/// Turns steamcmd's terse failures into something to act on.
public enum SteamCMDFailure {
    /// What joins steamcmd's message and the content log's line.
    public static let logMarker = "Steam's log:"
    /// What joins the content servers' lines, when they are quoted.
    public static let serversMarker = "Content servers:"

    /// Whether the update stopped fetching from Steam's content servers: a
    /// manifest or a download that failed, which the log words as "No
    /// connection" even when the Mac is online.
    static func isContentServers(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("manifest") || t.contains("no connection") || t.contains("timeout") || t.contains("0x602")
    }

    public static func explain(_ message: String) -> String {
        let m = message.lowercased()
        // Steam holds updates back while it counts the game as running.
        if m.contains("updates disabled") { return L("steamcmd.postponed") }
        if m.contains("disk") && (m.contains("space") || m.contains("full")) || m.contains("0x202") {
            return L("steamcmd.diskFull")
        }
        // Steam refused the anonymous account the code a manifest is fetched
        // with: it grants it for the public build's manifests, and an update
        // asks for the installed build's too when they are no longer cached
        // (issue #7). The log calls this "No connection".
        if m.contains("manifest request code") && m.contains("access denied") { return L("steamcmd.manifestDenied", message) }
        // Signed in, but the manifest could not be fetched from the content
        // servers: Steam for macOS working says nothing about steamcmd's own
        // connections, so a per-app firewall is the first suspect (issue #7).
        if m.contains("failed downloading") && m.contains("manifest") { return L("steamcmd.contentServers", message) }
        if m.contains("no connection") || m.contains("timeout") || m.contains("0x602") { return L("steamcmd.network") }
        if m.contains("write") { return L("steamcmd.diskWrite") }
        // "Update required" and "fully installed": the job ended without
        // downloading, and steamcmd says no more.
        if m.contains("0x6 after") { return L("steamcmd.nothingDone", message) }
        return message
    }
}
