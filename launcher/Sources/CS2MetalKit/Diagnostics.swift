import Foundation

/// A plain-text report of what the app sees on this Mac, for bug reports:
/// `CS2Metal --diagnose`. It changes nothing; the only network requests are
/// steamcmd's anonymous question for the offered build and GitHub's releases.
public enum Diagnostics {
    public static func report(bundle: BundledFiles, layout: Layout, steam: SteamPaths, repository: String?) async -> String {
        var lines: [String] = []
        func add(_ key: String, _ value: String) { lines.append(key.padding(toLength: 22, withPad: " ", startingAt: 0) + value) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func tidy(_ url: URL) -> String { url.path.replacingOccurrences(of: home, with: "~") }

        add("CS2 Metal", "\(AppVersion.current) (\(AppVersion.commit ?? "no commit"))")
        add("Mac", "\(SystemCheck.chip), macOS \(SystemCheck.systemVersion), Apple silicon: \(SystemCheck.isAppleSilicon)")
        add("App location", "\(SystemCheck.placement(of: bundle.contents.deletingLastPathComponent()))")
        add("Host", bundle.hasHost ? "carried" : "missing")
        add("Data folder", tidy(layout.home))
        if let free = SystemCheck.freeSpace(at: layout.home) { add("Free there", ByteFormat.string(free)) }

        let installation = Installation(layout: layout)
        add("steamcmd", installation.steamcmd ? "installed" : "missing")
        add("Game", installation.game ? "build \(installation.build ?? "?")" : "missing")
        add("Runtime", installation.runtime ? "installed" : "missing")
        add("Baseline", installation.baseline ? "recorded" : "missing")
        add("Video preset", FileManager.default.fileExists(atPath: layout.firstLaunch.path) ? "applied" : "not yet")

        let client = SteamClient(paths: steam)
        add("Steam", "\(client.status), running: \(client.isRunning), connection: \(client.connection)")
        add("Steam accounts", "\(SteamShortcuts.accountDirectories(steam.userdata).count)")
        add("In Steam library", "\(SteamShortcuts.isListed(userdata: steam.userdata, exe: bundle.contents.deletingLastPathComponent().path))")

        if installation.steamcmd {
            let offered = try? await SteamCMD(directory: layout.steamcmd).offeredBuild()
            add("Offered build", offered ?? "could not ask")
        }
        if let ids = await GameLauncher.deviceIDs(bundle: bundle) {
            add("GPU ids (Vulkan)", "vendor \(ids.vendor), device \(ids.device)")
        } else {
            add("GPU ids (Vulkan)", "vulkaninfo gave none")
        }
        if let repository {
            do {
                let latest = try await ReleaseChecker(repository: repository).latest()
                add("Newest release", latest.map { "\($0.tagName) (\(repository))" } ?? "none")
            } catch {
                add("Newest release", "could not ask \(repository): \(error.localizedDescription)")
            }
        } else {
            add("Newest release", "no repository in this build")
        }
        let host = HostTools(bundle: bundle, layout: layout, steam: steam)
        if bundle.hasShaderCache {
            add("Shader cache", await host.shaderStatus() ?? "could not ask the host")
            add("Pipeline record", "\(ByteFormat.string(HostTools.recordSize(layout))) in \(tidy(layout.pipelines))")
        } else {
            add("Shader cache", "not carried (no Fossilize in the host's bundle)")
        }
        let logs = (try? FileManager.default.contentsOfDirectory(atPath: layout.logs.path))?
            .filter { $0.hasPrefix("cs2-") }.sorted().last
        add("Last log", logs.map { tidy(layout.logs.appendingPathComponent($0)) } ?? "none")
        if let logs, let summary = HostTools.lastPipelineSummary(inLog: layout.logs.appendingPathComponent(logs)) {
            add("Its pipelines", summary)
        }
        // An update needs the installed build's manifests (issue #7).
        let wanted = DepotManifests.installed(appManifest: layout.appManifest)
        if !wanted.isEmpty {
            let fm = FileManager.default
            let cached = wanted.filter { fm.fileExists(atPath: steam.depotCache.appendingPathComponent($0).path) }.count
            let kept = wanted.filter { fm.fileExists(atPath: layout.depotManifests.appendingPathComponent($0).path) }.count
            add("Depot manifests", "\(wanted.count) installed: \(cached) in Steam's depotcache, \(kept) in the app's copy")
        }
        // What steamcmd and Steam last did with the game: why an update stopped.
        let contentText = SteamContentLog.tail(of: steam.contentLog)
        let content = contentText.map { SteamContentLog.entries(in: $0) } ?? []
        add("Steam content log", content.isEmpty ? "no lines about the game" : "its last \(min(content.count, 12)) lines about the game:")
        for entry in content.suffix(12) {
            let stamp = entry.time.map { ISO8601DateFormatter.string(from: $0, timeZone: .current, formatOptions: [.withFullDate, .withFullTime, .withSpaceBetweenDateAndTime]) }
            lines.append("  " + [stamp, entry.text.replacingOccurrences(of: home, with: "~", options: .caseInsensitive)].compactMap { $0 }.joined(separator: " "))
        }
        // The game's lines say only "No connection" when the content servers
        // fail; theirs say which server and how.
        let servers = contentText.map { SteamContentLog.contentServers(in: $0, since: content.last?.time.map { $0.addingTimeInterval(-600) }) } ?? []
        add("Content servers", servers.isEmpty ? "nothing logged" : "\(servers.count) lines:")
        for line in servers { lines.append("  " + line.replacingOccurrences(of: home, with: "~", options: .caseInsensitive)) }
        return lines.joined(separator: "\n")
    }
}
