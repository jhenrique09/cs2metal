@testable import CS2MetalKit
import Foundation
import Testing

struct KeyValuesTests {
    @Test func theInstalledBuildComesFromTheAppManifest() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = dir.appendingPathComponent("appmanifest_730.acf")
        try """
        "AppState"
        {
        \t"appid"\t\t"730"
        \t"buildid"\t\t"26879581"
        \t"InstalledDepots"
        \t{
        \t\t"2347770" { "manifest" "1" "size" "2" }
        \t}
        }
        """.write(to: manifest, atomically: true, encoding: .utf8)
        #expect(GameBuild.installed(manifest: manifest) == "26879581")
        #expect(GameBuild.installed(manifest: dir.appendingPathComponent("none")) == nil)
    }

    @Test func theOfferedBuildIsThePublicBranchsAmidConsoleChatter() {
        let output = """
        Redirecting stderr to '/tmp/stderr.txt'
        Logging in user 'anonymous' to Steam Public...OK
        AppID : 730, change number : 1/2, last change : Fri Nov 28 2026
        "730"
        {
        \t"common" { "name" "Counter-Strike 2" }
        \t"depots"
        \t{
        \t\t"branches"
        \t\t{
        \t\t\t"beta" { "buildid" "111" }
        \t\t\t"public"
        \t\t\t{
        \t\t\t\t"buildid"\t\t"26901234"
        \t\t\t\t"timeupdated"\t\t"1795752483"
        \t\t\t}
        \t\t}
        \t}
        }
        Unloading Steam API...OK
        """
        #expect(GameBuild.offered(appInfo: output) == "26901234")
        #expect(GameBuild.offered(appInfo: "Logging in user 'anonymous'... FAILED") == nil)
    }

    @Test func malformedTextIsAnErrorNotACrash() {
        #expect(throws: KeyValues.ParseError.self) { try KeyValues.parse("\"a\" { \"b\" ") }
        #expect(throws: KeyValues.ParseError.self) { try KeyValues.parse("}") }
        #expect((try? KeyValues.parse("\"a\" \"b\" // c\n \"d\" { }"))?["A"]?.string == "b")
    }
}

struct BinaryVDFTests {
    @Test func theShortcutIDMatchesThePythonTool() {
        #expect(SteamShortcuts.shortcutID(name: "Counter-Strike 2", exe: "\"/Applications/CS2 Metal.app\"") == -158_741_631)
    }

    @Test func aNewListIsWrittenAsThePythonToolWritesIt() throws {
        var entries: [BinaryVDF.Entry] = []
        #expect(SteamShortcuts.add(to: &entries, name: "Counter-Strike 2", exe: "/Applications/CS2 Metal.app", icon: "/tmp/i.icns"))
        let hex = BinaryVDF.serialize(entries).map { String(format: "%02x", $0) }.joined()
        // tools/steam_shortcuts.py's bytes for the same entry.
        let python = "0073686f727463757473000030000261707069640081cb89f6014170704e616d6500436f756e7465722d537472696b652032000145786500222f4170706c69636174696f6e732f435332204d6574616c2e617070220001537461727444697200222f4170706c69636174696f6e732f22000169636f6e002f746d702f692e69636e73000153686f7274637574506174680000014c61756e63684f7074696f6e73000002497348696464656e000000000002416c6c6f774465736b746f70436f6e666967000100000002416c6c6f774f7665726c61790001000000024f70656e56520000000000024465766b69740000000000014465766b697447616d6549440000024465766b69744f7665727269646541707049440000000000024c617374506c617954696d65000000000001466c617470616b4170704944000000746167730008080808"
        #expect(hex == python)
        #expect(try BinaryVDF.parse(BinaryVDF.serialize(entries)) == entries)
    }

    @Test func anExistingEntryIsUpdatedNotDuplicated() throws {
        var entries: [BinaryVDF.Entry] = [.init("shortcuts", .map([
            .init("0", .map([.init("AppName", .string("Other")), .init("Exe", .string("\"/x.app\""))])),
        ]))]
        #expect(SteamShortcuts.add(to: &entries, name: "CS", exe: "/y.app", icon: ""))
        #expect(!SteamShortcuts.add(to: &entries, name: "CS", exe: "/y.app", icon: ""))
        #expect(SteamShortcuts.add(to: &entries, name: "CS", exe: "/y.app", icon: "/i.icns"))
        guard case let .map(list) = entries[0].value else { Issue.record("no map"); return }
        #expect(list.map(\.key) == ["0", "1"])
    }

    @Test func anEntryForTheBundleBecomesTheProgramWithPlay() throws {
        let program = "/Applications/CS2 Metal.app/Contents/MacOS/CS2Metal"
        var entries: [BinaryVDF.Entry] = []
        #expect(SteamShortcuts.add(to: &entries, name: "Counter-Strike 2", exe: "/Applications/CS2 Metal.app", icon: "/i.icns"))
        #expect(SteamShortcuts.add(to: &entries, name: "Counter-Strike 2", exe: program, icon: "/i.icns",
                                   launchOptions: "--play", replacing: ["/Applications/CS2 Metal.app"]))
        guard case let .map(list) = entries[0].value, list.count == 1, case let .map(fields) = list[0].value else {
            Issue.record("expected one entry"); return
        }
        func value(_ key: String) -> BinaryVDF? { fields.first { $0.key == key }?.value }
        #expect(value("Exe") == .string("\"\(program)\""))
        #expect(value("StartDir") == .string("\"/Applications/CS2 Metal.app/Contents/MacOS/\""))
        #expect(value("LaunchOptions") == .string("--play"))
        #expect(value("appid") == .int(SteamShortcuts.shortcutID(name: "Counter-Strike 2", exe: "\"\(program)\"")))
        #expect(!SteamShortcuts.add(to: &entries, name: "Counter-Strike 2", exe: program, icon: "/i.icns",
                                    launchOptions: "--play", replacing: ["/Applications/CS2 Metal.app"]))
    }

    @Test func truncatedOrUnknownDataIsAnError() {
        let good = BinaryVDF.serialize([.init("shortcuts", .map([.init("a", .int(7))]))])
        for cut in 0..<good.count {
            #expect(throws: BinaryVDF.FormatError.self) { try BinaryVDF.parse(good.prefix(cut)) }
        }
        #expect(throws: BinaryVDF.FormatError.unknownType(0x07)) { try BinaryVDF.parse(Data([0x07, 0x61, 0x00])) }
        #expect(throws: BinaryVDF.FormatError.trailingData) { try BinaryVDF.parse(good + Data([0])) }
    }

    @Test func everyAccountGetsTheEntryAndABackupOnce() throws {
        let userdata = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: userdata) }
        let fm = FileManager.default
        for account in ["0", "123", "456", "anonymous"] {
            try fm.createDirectory(at: userdata.appendingPathComponent("\(account)/config"), withIntermediateDirectories: true)
        }
        let existing = BinaryVDF.serialize([.init("shortcuts", .map([]))])
        try existing.write(to: userdata.appendingPathComponent("456/config/shortcuts.vdf"))

        let changed = try SteamShortcuts.addToAccounts(userdata: userdata, name: "Counter-Strike 2", exe: "/A/CS2 Metal.app", icon: "")
        #expect(changed == ["123", "456"])
        #expect(fm.fileExists(atPath: userdata.appendingPathComponent("456/config/shortcuts.vdf.before-cs2metal").path))
        #expect(!fm.fileExists(atPath: userdata.appendingPathComponent("123/config/shortcuts.vdf.before-cs2metal").path))
        #expect(!fm.fileExists(atPath: userdata.appendingPathComponent("0/config/shortcuts.vdf").path))
        #expect(SteamShortcuts.isListed(userdata: userdata, exe: "/A/CS2 Metal.app"))
        #expect(try SteamShortcuts.addToAccounts(userdata: userdata, name: "Counter-Strike 2", exe: "/A/CS2 Metal.app", icon: "").isEmpty)
        let backup = try Data(contentsOf: userdata.appendingPathComponent("456/config/shortcuts.vdf.before-cs2metal"))
        #expect(backup == existing)
    }
}

struct SteamCMDTests {
    @Test func progressLinesAreRead() {
        #expect(SteamCMDEvent.parse(" Update state (0x61) downloading, progress: 45.67 (27934567890 / 61171234567)")
            == .state(SteamCMDState(code: 0x61, name: "downloading"), fraction: 0.4567, done: 27_934_567_890, total: 61_171_234_567))
        guard case let .state(state, _, _, _)? = SteamCMDEvent.parse(" Update state (0x81) verifying update, progress: 3.00 (1 / 2)")
        else { Issue.record("no state"); return }
        #expect(state.kind == .verifying)
        #expect(SteamCMDEvent.parse("[ 37%] Downloading update (1,234 of 45,678 KB)...") == .updatingItself(0.37))
        #expect(SteamCMDEvent.parse("[----] Extracting package...") == .updatingItself(nil))
        #expect(SteamCMDEvent.parse("Success! App '730' fully installed.") == .success)
        #expect(SteamCMDEvent.parse("ERROR! Failed to install app '730' (No subscription)")
            == .failure("ERROR! Failed to install app '730' (No subscription)"))
        #expect(SteamCMDEvent.parse("Loading Steam API...OK") == nil)
        #expect(SteamCMDEvent.parse("") == nil)
    }

    @Test func diskFullIsExplained() {
        Localizer.shared.configure(resources: launcherRoot.appendingPathComponent("Resources"), language: .english)
        #expect(SteamCMDFailure.explain("Error! App '730' state is 0x202 after update job.").contains("disk is full"))
        #expect(SteamCMDFailure.explain("something else") == "something else")
    }

    @Test func aJobThatEndedWithoutDownloadingIsExplained() {
        Localizer.shared.configure(resources: launcherRoot.appendingPathComponent("Resources"), language: .english)
        let bare = "Error! App '730' state is 0x6 after update job."
        #expect(SteamCMDFailure.explain(bare).contains("without downloading"))
        #expect(SteamCMDFailure.explain(bare).contains(bare))
        let held = bare + " Steam's log: App 730 updates disabled for 900 seconds (until Tue Dec  1 19:01:34 2026)"
        #expect(SteamCMDFailure.explain(held).contains("counts the game as running"))
        let full = bare + " Steam's log: AppID 730 update canceled : Not enough disk space"
        #expect(SteamCMDFailure.explain(full).contains("disk is full"))
        let manifest = bare + " Steam's log: AppID 730 update canceled : Failed downloading 1 manifests (No connection)"
        #expect(SteamCMDFailure.explain(manifest).contains("firewall"))
        #expect(SteamCMDFailure.explain(manifest).contains(manifest))
        #expect(SteamCMDFailure.explain("Error! App '730' state is 0x602 after update job.").contains("could not be reached"))
        let denied = manifest + " Content servers: Got 32 download sources and 0 caching proxies via ContentServerDirectoryService::BYieldingGetServersForSteamPipe (CellID 5 / Launcher 3) | CDepotDownloadMgr::BYldRequestDepotManifest(App: 730, Depot: 2347770, Manifest: 5924479096069937098, branch: ): Failed to get manifest request code, 'Access Denied'"
        #expect(SteamCMDFailure.explain(denied).contains("Your network is fine"))
        #expect(!SteamCMDFailure.explain(denied).contains("firewall"))
    }
}

struct ContentLogTests {
    static let log = """
    [2026-11-30 22:44:55] AppID 730 state changed : Update Required,Fully Installed,
    [2026-11-30 22:44:55] AppID 730 scheduler update : Priority First, not played for 185413 seconds, update disabled for 0 seconds
    [2026-11-30 22:47:02] AppID 730 update started : download 0/36084880, store 0/0, reuse 0/180439249, delta 0/0, stage 0/232228508
    [2026-11-30 22:47:08] AppID 730 scheduler finished : removed from schedule (result No Error, state 0xc)
    [2026-11-30 22:50:00] AppID 440 update canceled : Failed to write
    [2026-12-01 18:46:34] App 730 updates disabled for 900 seconds (until Tue Dec  1 19:01:34 2026)
    [2026-12-01 18:46:40] AppID 730 scheduler finished : removed from schedule (result Suspended, state 0x6)
    [2026-12-01 18:46:41] App 730 update disable timer expired 12 seconds ago (or is invalid).  Clearing value.
    """

    static func date(_ text: String) -> Date {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format.date(from: text)!
    }

    @Test func onlyTheGamesLinesAreRead() {
        let entries = SteamContentLog.entries(in: Self.log)
        #expect(entries.count == 7)
        #expect(entries.allSatisfy { !$0.text.contains("440") })
        #expect(entries.first?.time == Self.date("2026-11-30 22:44:55"))
        #expect(entries.first?.text == "AppID 730 state changed : Update Required,Fully Installed,")
    }

    @Test func theLastReasonSinceTheJobStartedIsTaken() {
        // The cause outranks the job's end that follows it.
        #expect(SteamContentLog.reason(in: Self.log, since: Self.date("2026-12-01 18:46:00"))
            == "App 730 updates disabled for 900 seconds (until Tue Dec  1 19:01:34 2026)")
        #expect(SteamContentLog.reason(in: Self.log, since: Self.date("2026-12-01 18:46:36"))
            == "AppID 730 scheduler finished : removed from schedule (result Suspended, state 0x6)")
        #expect(SteamContentLog.reason(in: Self.log, since: Self.date("2026-12-01 18:47:00")) == nil)
    }

    @Test func aJobThatEndedWellGivesNoReason() {
        #expect(SteamContentLog.reason(in: Self.log, since: Self.date("2026-11-30 22:44:00"))
            == "App 730 updates disabled for 900 seconds (until Tue Dec  1 19:01:34 2026)")
        let good = Self.log.split(separator: "\n").prefix(4).joined(separator: "\n")
        #expect(SteamContentLog.reason(in: good) == nil)
        #expect(SteamContentLog.reason(in: "") == nil)
        #expect(SteamContentLog.reason(in: "[garbage\n]]]\nApp 730") == nil)
    }

    @Test func steamcmdsFailureQuotesTheLog() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("content_log.txt")
        try Self.log.write(to: log, atomically: true, encoding: .utf8)
        let steamcmd = SteamCMD(directory: dir, contentLog: log)
        let message = steamcmd.withReason("Error! App '730' state is 0x6 after update job.", since: Self.date("2026-12-01 18:46:00"))
        #expect(message.hasSuffix("Steam's log: App 730 updates disabled for 900 seconds (until Tue Dec  1 19:01:34 2026)"))
        #expect(SteamCMD(directory: dir).withReason("x", since: Date()) == "x")
        #expect(SteamContentLog.tail(of: log, bytes: 10)?.count == 10)
    }
}

struct ContentServerTests {
    /// Issue #7's job, with the server lines the game's own lines leave out.
    static let log = """
    [2026-12-02 17:30:40] HTTP (SteamCache,1) - cache1-xyz1.steamcontent.com (0.0.0.0:0 / 0.0.0.0:0, host: cache1-xyz1.steamcontent.com): Connection has been idle for '61' seconds, closing
    [2026-12-02 17:31:13] Got 0 download sources and 0 caching proxies via ContentServerDirectoryService::BYieldingGetServersForSteamPipe (CellID 1 / Launcher 3)
    [2026-12-02 17:31:13] AppID 730 App update changed : Running Update,Reconfiguring,
    [2026-12-02 17:31:13] HTTPS (SteamCache,2) - cache2-xyz1.steamcontent.com (1.2.3.4:443 / 1.2.3.4:443, host: cache2-xyz1.steamcontent.com): cache2-xyz1.steamcontent.com/depot/1/manifest/2/5/3 - manifest request received 200 (OK) HTTP response
    [2026-12-02 17:31:14] HTTPS (SteamCache,3) - cache3-xyz1.steamcontent.com (1.2.3.5:443 / 1.2.3.5:443, host: cache3-xyz1.steamcontent.com): cache3-xyz1.steamcontent.com/depot/1/manifest/2/5/3 - manifest request received 401 (Unauthorized) HTTP response
    [2026-12-02 17:31:14] HTTPS (SteamCache,3) - cache3-xyz1.steamcontent.com (1.2.3.5:443 / 1.2.3.5:443, host: cache3-xyz1.steamcontent.com): cache3-xyz1.steamcontent.com/depot/1/manifest/2/5/3 - manifest request received 401 (Unauthorized) HTTP response
    [2026-12-02 17:31:14] GetCellList - failed to get AppData for WinUI
    [2026-12-02 17:31:14] AppID 730 update canceled : Failed downloading 1 manifests (No connection)
    [2026-12-02 17:31:14] AppID 730 scheduler finished : removed from schedule (result No connection, state 0xe)
    """

    @Test func theSourcesAndTheServersFailuresAreRead() {
        let lines = SteamContentLog.contentServers(in: Self.log, since: ContentLogTests.date("2026-12-02 17:31:00"))
        #expect(lines.count == 2)
        #expect(lines.first?.hasPrefix("Got 0 download sources") == true)
        #expect(lines.last?.hasSuffix("received 401 (Unauthorized) HTTP response") == true)
        #expect(SteamContentLog.contentServers(in: Self.log, since: ContentLogTests.date("2026-12-02 17:32:00")).isEmpty)
        #expect(SteamContentLog.contentServers(in: "").isEmpty)
        #expect(SteamContentLog.contentServers(in: ContentLogTests.log).isEmpty)
    }

    @Test func onlyAFailureToReachTheServersQuotesThem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("content_log.txt")
        try Self.log.write(to: log, atomically: true, encoding: .utf8)
        let steamcmd = SteamCMD(directory: dir, contentLog: log)
        let message = steamcmd.withReason("Error! App '730' state is 0x6 after update job.", since: ContentLogTests.date("2026-12-02 17:31:00"))
        #expect(message.contains("Steam's log: AppID 730 update canceled : Failed downloading 1 manifests (No connection)"))
        #expect(message.contains("Content servers: Got 0 download sources"))
        #expect(message.hasSuffix("received 401 (Unauthorized) HTTP response"))

        try ContentLogTests.log.write(to: log, atomically: true, encoding: .utf8)
        let held = steamcmd.withReason("x", since: ContentLogTests.date("2026-12-01 18:46:00"))
        #expect(!held.contains("Content servers:"))
    }
}

struct SteamClientTests {
    @Test func theConnectionStateIsTheLastOneLogged() {
        let on = """
        [2026-11-28 15:40:00] [Connecting, 0, 0] [a:1:N] Connect()
        [2026-11-28 15:40:02] [Logged On, 4, 3] [a:1:N] LogOnResponse()
        [2026-11-28 16:13:11] CClientJobGetClientUpdateHosts: cached version not expired
        """
        #expect(SteamClient.connection(log: on) == .signedIn)
        let off = on + "\n[2026-11-28 17:00:00] [Logging Off, 0, 3] [a:1:N] Log session ended"
        #expect(SteamClient.connection(log: off) == .signedOut)
        #expect(SteamClient.connection(log: "nothing here") == .unknown)
    }

    @Test func steamsTwoProgramsAreToldApartByTheirPaths() {
        let client = "~/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steam_osx"
        let bootstrapper = "/Applications/Steam.app/Contents/MacOS/steam_osx"
        let others = [(pid_t(7), "~/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/ipcserver"),
                      (pid_t(8), "/opt/elsewhere/steam_osx")]

        let closed = SteamClient.processes(others)
        #expect(closed.closed && !closed.starting)

        let starting = SteamClient.processes(others + [(10, bootstrapper)])
        #expect(starting == .init(bootstrapper: 10, client: nil))
        #expect(starting.starting && !starting.closed)

        let running = SteamClient.processes([(11, client)] + others)
        #expect(running == .init(bootstrapper: nil, client: 11))
        #expect(!running.starting && !running.closed)

        let both = SteamClient.processes([(10, "~/Applications/Steam.app/Contents/MacOS/steam_osx"), (11, client)])
        #expect(both == .init(bootstrapper: 10, client: 11))
        #expect(!both.starting)
    }
}

struct VersionTests {
    @Test func versionsCompareAsSemanticVersioningSays() {
        func v(_ s: String) -> SemanticVersion { SemanticVersion(s)! }
        #expect(v("v0.2.0") < v("0.10.0"))
        #expect(v("1.0.0-beta.2") < v("1.0.0-beta.10"))
        #expect(v("1.0.0-beta") < v("1.0.0"))
        #expect(v("1.0") == v("1.0.0"))
        #expect(!(v("1.2.3") < v("1.2.3")))
        #expect(SemanticVersion("main") == nil)
        #expect(SemanticVersion("1..2") == nil)
        #expect(v("2.0.0+build.5").description == "2.0.0")
    }

    @Test func checksumsAreFoundByName() {
        let sums = """
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  CS2Metal-0.2.0.zip
        FEDCBA9876543210FEDCBA9876543210FEDCBA9876543210FEDCBA9876543210 *CS2Metal-0.2.0.dmg
        """
        #expect(Checksum.expected(in: sums, for: "CS2Metal-0.2.0.zip")?.hasPrefix("0123") == true)
        #expect(Checksum.expected(in: sums, for: "CS2Metal-0.2.0.dmg")?.hasPrefix("fedc") == true)
        #expect(Checksum.expected(in: sums, for: "other") == nil)
    }

    @Test func aFileHashesToItsSHA256() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a")
        try Data("abc".utf8).write(to: file)
        #expect(try Checksum.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func aReleaseNamesItsArchiveAndChecksums() throws {
        let json = """
        {"tag_name": "v0.2.0", "name": null, "body": "Notes", "html_url": "https://github.com/o/r/releases/tag/v0.2.0",
         "prerelease": false, "draft": false, "assets": [
           {"name": "CS2Metal-0.2.0.dmg", "browser_download_url": "https://github.com/o/r/releases/download/v0.2.0/CS2Metal-0.2.0.dmg", "size": 10},
           {"name": "CS2Metal-0.2.0.zip", "browser_download_url": "https://github.com/o/r/releases/download/v0.2.0/CS2Metal-0.2.0.zip", "size": 9},
           {"name": "SHA256SUMS", "browser_download_url": "https://github.com/o/r/releases/download/v0.2.0/SHA256SUMS", "size": 1}]}
        """
        let release = try JSONDecoder().decode(Release.self, from: Data(json.utf8))
        #expect(release.version == SemanticVersion("0.2.0"))
        #expect(release.appArchive?.name == "CS2Metal-0.2.0.zip")
        #expect(release.checksums?.size == 1)
    }
}

struct LaunchTests {
    let bundle = BundledFiles(app: URL(fileURLWithPath: "/Applications/CS2 Metal.app"))
    let layout = Layout(home: URL(fileURLWithPath: "/Users/user/cs2-metal"))
    let steam = SteamPaths(root: URL(fileURLWithPath: "/nonexistent/Steam"))

    @Test func anOnlineStartPassesNoInsecureAndPointsAtTheBundledLibraries() {
        let plan = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam,
                                     options: LaunchOptions(online: true, extraArguments: "+map de_dust2 -novid"),
                                     now: Date(timeIntervalSince1970: 0), base: ["HOME": "/Users/user", "DYLD_X": "1", "VULKAN_SDK": "/x"])
        #expect(plan.online)
        #expect(!plan.arguments.contains("-insecure"))
        #expect(plan.arguments.prefix(1) == ["run"])
        #expect(Array(plan.arguments.suffix(5)) == ["-condebug", "-nojoy", "+map", "de_dust2", "-novid"])
        #expect(plan.arguments.contains("/Users/user/cs2-metal/data/shims"))
        #expect(plan.arguments.contains("/Applications/CS2 Metal.app/Contents/Resources/guest"))
        #expect(plan.hostApp.path == "/Applications/CS2 Metal.app/Contents/Helpers/Counter-Strike 2.app")
        #expect(plan.environment["CS2METAL_SDL3"] == "/Applications/CS2 Metal.app/Contents/Frameworks/SDL3.framework/SDL3")
        #expect(plan.environment["VK_DRIVER_FILES"]?.hasSuffix("Resources/vulkan/icd.d/MoltenVK_icd.json") == true)
        #expect(plan.environment["CS2METAL_LOG"]?.hasPrefix("/Users/user/cs2-metal/logs/cs2-") == true)
        #expect(plan.environment["CS2METAL_NO_INTRO"] == "1")
        #expect(plan.environment["DYLD_X"] == nil)
        #expect(plan.environment["VULKAN_SDK"] == nil)
        // No overlay renderer at that Steam: none inserted.
        #expect(plan.environment["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(plan.environment["CS2METAL_NO_OVERLAY"] == "1")
        #expect(plan.environment["HOME"] == "/Users/user")
    }

    @Test func theOverlayIsInsertedWhenSteamHasIt() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let steam = SteamPaths(root: root)
        try FileManager.default.createDirectory(at: steam.client, withIntermediateDirectories: true)
        try Data().write(to: steam.overlayRenderer)
        let on = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(), base: [:])
        #expect(on.environment["DYLD_INSERT_LIBRARIES"] == steam.overlayRenderer.path)
        #expect(on.environment["SteamAppId"] == "730")
        #expect(on.environment["CS2METAL_NO_OVERLAY"] == nil)
        let off = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(overlay: false), base: [:])
        #expect(off.environment["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(off.environment["CS2METAL_NO_OVERLAY"] == "1")
    }

    @Test func pipelinesAreCompiledWithoutHoldingTheFrameUnlessTurnedOff() {
        let on = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(), base: [:])
        #expect(on.environment["CS2METAL_ASYNC_PIPELINES"] == "1")
        let off = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam,
                                    options: LaunchOptions(asyncPipelines: false), base: [:])
        #expect(off.environment["CS2METAL_ASYNC_PIPELINES"] == "0")
    }

    @Test func translationsAreKeptUnlessTheEnvironmentSaysWhereOrNot() {
        let kept = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(), base: [:])
        #expect(kept.environment["CS2METAL_TRANSLATIONS"] == layout.translations.path)
        #expect(layout.translations.path.hasSuffix("/data/translations"))
        let elsewhere = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(),
                                          base: ["CS2METAL_TRANSLATIONS": "/elsewhere"])
        #expect(elsewhere.environment["CS2METAL_TRANSLATIONS"] == "/elsewhere")
        // Set to nothing, the host keeps none.
        let none = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(),
                                     base: ["CS2METAL_TRANSLATIONS": ""])
        #expect(none.environment["CS2METAL_TRANSLATIONS"] == "")
    }

    @Test func aBackgroundStartIsNotBroughtForward() {
        let tour = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam,
                                     options: LaunchOptions(online: false, background: true), base: [:])
        #expect(tour.background)
        #expect(tour.environment["CS2METAL_BACKGROUND"] == "1")
        let play = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam, options: LaunchOptions(), base: [:])
        #expect(!play.background)
        #expect(play.environment["CS2METAL_BACKGROUND"] == nil)
    }

    @Test func anOfflineStartPassesInsecure() {
        let offline = GameLauncher.plan(bundle: bundle, layout: layout, steam: steam,
                                        options: LaunchOptions(online: false), base: [:])
        #expect(!offline.online)
        #expect(offline.arguments.contains("-insecure"))
    }

    @Test func typedOptionsAreSplitLikeAShell() {
        #expect(GameLauncher.splitArguments("  +map de_dust2   -w 1920 ") == ["+map", "de_dust2", "-w", "1920"])
        #expect(GameLauncher.splitArguments("+name \"two words\" '' x") == ["+name", "two words", "", "x"])
        #expect(GameLauncher.splitArguments("-offline -native +x") == ["+x"])
        #expect(GameLauncher.splitArguments("").isEmpty)
    }

    @Test func deviceIDsAreReadFromVulkaninfo() {
        let summary = """
        Devices:
        ========
        GPU0:
        \tapiVersion         = 1.4.323
        \tvendorID           = 0x106b
        \tdeviceID           = 0x1a020209
        \tdeviceType         = PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU
        """
        let ids = GameLauncher.parseDeviceIDs(summary)
        #expect(ids?.vendor == "4203")
        #expect(ids?.device == "436339209")
        #expect(GameLauncher.parseDeviceIDs("no devices") == nil)
    }

    @Test func theLayoutMatchesTheScripts() {
        #expect(layout.game.path == "/Users/user/cs2-metal/data/cs2-linux")
        #expect(layout.runtimeFiles.path == "/Users/user/cs2-metal/data/sniper/files")
        #expect(layout.baseline.path == "/Users/user/cs2-metal/data/baselines/cs2-linux.json")
        #expect(layout.consoleLog.path == "/Users/user/cs2-metal/data/cs2-linux.overlay/game/csgo/console.log")
        #expect(Layout.defaultHome(environment: ["CS2METAL_HOME": "/tmp/h"]).path == "/tmp/h")
    }

    @Test func aConsoleLogIsKeptOnceByItsTime() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let layout = Layout(home: home)
        try FileManager.default.createDirectory(at: layout.consoleLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "log".write(to: layout.consoleLog, atomically: true, encoding: .utf8)
        GameLauncher.keepConsoleLog(layout: layout)
        GameLauncher.keepConsoleLog(layout: layout)
        let kept = try FileManager.default.contentsOfDirectory(atPath: layout.logs.path)
        #expect(kept.count == 1)
        #expect(kept.first?.hasPrefix("console-") == true)
    }

    @Test func theDiskImageAndTranslocationAreRecognized() {
        #expect(SystemCheck.placement(of: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/CS2 Metal.app")) == .translocated)
        #expect(SystemCheck.placement(of: URL(fileURLWithPath: "/Applications/CS2 Metal.app")) == .installed)
    }
}

struct SteamRuntimeTests {
    /// install.sh reads tools/runtime-libraries.txt; the app carries its own copy.
    @Test func theAppExtractsTheSameLibrariesAsInstallSh() throws {
        let list = launcherRoot.deletingLastPathComponent().appendingPathComponent("tools/runtime-libraries.txt")
        let sonames = try String(contentsOf: list, encoding: .utf8)
            .split(separator: "\n").map(String.init)
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        #expect(sonames == SteamRuntime.libraries)
        let script = launcherRoot.deletingLastPathComponent().appendingPathComponent("install.sh")
        #expect(try String(contentsOf: script, encoding: .utf8).contains("thai_dictionary=\(SteamRuntime.thaiDictionary)\n"))
    }

    /// libtier0 links against libuuid: a runtime without it stops the game at
    /// its first library (issue 3).
    @Test func aRuntimeIsInstalledOnlyWithEveryLibrary() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let layout = Layout(home: home)
        let runtime = SteamRuntime(layout: layout)
        let libs = layout.runtimeLibraries
        try FileManager.default.createDirectory(at: libs, withIntermediateDirectories: true)
        for soname in ["libstdc++.so.6", "libgcc_s.so.1"] {
            try Data().write(to: libs.appendingPathComponent(soname))
        }
        #expect(!runtime.isInstalled)
        #expect(runtime.missingLibraries.contains("libuuid.so.1"))

        for soname in SteamRuntime.libraries where soname != "libuuid.so.1" {
            try? Data().write(to: libs.appendingPathComponent(soname))
        }
        // A link whose file was not extracted is no library.
        try FileManager.default.createSymbolicLink(atPath: libs.appendingPathComponent("libuuid.so.1").path,
                                                   withDestinationPath: "libuuid.so.1.3.0")
        #expect(runtime.missingLibraries == ["libuuid.so.1"])
        try Data().write(to: libs.appendingPathComponent("libuuid.so.1.3.0"))
        #expect(runtime.missingLibraries.isEmpty)

        // Nor is one without libthai's dictionary: Thai text ends the game.
        #expect(!runtime.isInstalled)
        let dictionary = layout.runtimeFiles.appendingPathComponent(SteamRuntime.thaiDictionary)
        try FileManager.default.createDirectory(at: dictionary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: dictionary)
        #expect(runtime.isInstalled)
        #expect(Installation(layout: layout).runtime)
    }

    @Test func tarIncludesEachLibraryAndTheFileItsLinkNames() {
        let patterns = SteamRuntime.extractPatterns
        #expect(patterns.count == (SteamRuntime.libraries.count + 1) * 2)
        #expect(patterns.contains("*/share/libthai/thbrk.tri"))
        #expect(patterns.contains("*/x86_64-linux-gnu/libuuid.so.1*"))
        #expect(patterns.contains("*/x86_64-linux-gnu/libstdc++.so.6*"))
    }
}

struct ShaderCacheTests {
    /// An app whose host bundle carries Fossilize and whose host answers
    /// `shaders prepare` with `script`, recording its arguments.
    func app(_ root: URL, script: String, fossilize: Bool = true) throws -> BundledFiles {
        let bundle = BundledFiles(app: root.appendingPathComponent("CS2 Metal.app", isDirectory: true))
        let fm = FileManager.default
        try fm.createDirectory(at: bundle.hostProgram.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body = "#!/bin/sh\necho \"$* | $VK_DRIVER_FILES | $CS2METAL_VULKAN_LOADER\" > \"\(root.path)/args\"\n\(script)\n"
        try body.write(to: bundle.hostProgram, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundle.hostProgram.path)
        if fossilize {
            try fm.createDirectory(at: bundle.pipelineLayer, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: bundle.pipelineLayer.appendingPathComponent("VkLayer_fossilize.json"))
            try Data("#!/bin/sh\n".utf8).write(to: bundle.pipelineReplayer)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundle.pipelineReplayer.path)
        }
        return bundle
    }

    @Test func theGameRecordsItsPipelinesWhenTheAppCarriesFossilize() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = Layout(home: root.appendingPathComponent("cs2-metal"))
        let steam = SteamPaths(root: root.appendingPathComponent("Steam"))
        let with = GameLauncher.plan(bundle: try app(root, script: "exit 0"), layout: layout, steam: steam,
                                     options: LaunchOptions(), base: [:])
        #expect(with.environment["CS2METAL_PIPELINE_LAYER"]?.hasSuffix("Counter-Strike 2.app/Contents/Resources/vulkan/explicit_layer.d") == true)
        #expect(with.environment["CS2METAL_PIPELINE_CACHE"] == layout.pipelines.path)
        let other = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: other) }
        let without = GameLauncher.plan(bundle: try app(other, script: "exit 0", fossilize: false), layout: layout,
                                        steam: steam, options: LaunchOptions(), base: [:])
        #expect(without.environment["CS2METAL_PIPELINE_LAYER"] == nil)
        #expect(without.environment["CS2METAL_PIPELINE_CACHE"] == nil)
    }

    @Test func progressLinesAreRead() {
        #expect(HostTools.parseShaderProgress("progress 3 313")! == (3, 313))
        #expect(HostTools.parseShaderProgress("progress 3") == nil)
        #expect(HostTools.parseShaderProgress("cs2metal: replaying the record") == nil)
    }

    @Test func aReplayReportsItsProgressAndCount() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try app(root, script: "echo 'progress 0 2'; echo 'progress 1 2'; echo 'progress 2 2'")
        let host = HostTools(bundle: bundle, layout: Layout(home: root.appendingPathComponent("cs2-metal")))
        let seen = Collected()
        let outcome = try await host.prepareShaders { done, total in seen.add("\(done)/\(total)") }
        #expect(outcome == .replayed(2))
        #expect(seen.items == ["0/2", "1/2", "2/2"])
        let args = try String(contentsOf: root.appendingPathComponent("args"), encoding: .utf8)
        #expect(args.hasPrefix("shaders prepare --record \(root.path)/cs2-metal/data/pipelines | "))
        #expect(args.contains("Resources/vulkan/icd.d/MoltenVK_icd.json | "))
        #expect(args.hasSuffix("Frameworks/libvulkan.1.dylib\n"))
    }

    @Test func aReadyCacheABusyRecordAndAFailureAreToldApart() async throws {
        for (script, expected) in [("exit 0", ShaderPreparation.ready), ("exit 3", .busy)] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let host = HostTools(bundle: try app(root, script: script), layout: Layout(home: root))
            #expect(try await host.prepareShaders() == expected)
        }
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let failing = HostTools(bundle: try app(root, script: "echo 'no device' >&2; exit 1"), layout: Layout(home: root))
        await #expect(throws: SetupError.host("no device")) { try await failing.prepareShaders() }
        let without = HostTools(bundle: try app(try temporaryDirectory(), script: "exit 0", fossilize: false),
                                layout: Layout(home: root))
        #expect(try await without.prepareShaders() == .unavailable)
    }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var items: [String] { lock.withLock { values } }
    func add(_ value: String) { lock.withLock { values.append(value) } }
}

struct MapTourTests {
    @Test func onlyBombAndHostageMapsAreVisited() {
        #expect(MapTour.mapName("de_dust2.vpk") == "de_dust2")
        #expect(MapTour.mapName("cs_office.vpk") == "cs_office")
        #expect(MapTour.mapName("ar_shoots.vpk") == nil)
        #expect(MapTour.mapName("de_dust2_vanity.vpk") == nil)
        #expect(MapTour.mapName("de_dust2.vpk.sig") == nil)
        #expect(MapTour.mapName("lobby_mapveto.vpk") == nil)
    }

    @Test func theInstalledMapsAreListedInOrder() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = Layout(home: root)
        let maps = layout.game.appendingPathComponent("game/csgo/maps", isDirectory: true)
        try FileManager.default.createDirectory(at: maps, withIntermediateDirectories: true)
        for name in ["de_nuke.vpk", "ar_baggage.vpk", "cs_italy.vpk", "de_anubis.vpk", "de_nuke_vanity.vpk"] {
            try Data().write(to: maps.appendingPathComponent(name))
        }
        #expect(MapTour.maps(in: layout) == ["cs_italy", "de_anubis", "de_nuke"])
        #expect(MapTour.maps(in: Layout(home: root.appendingPathComponent("none"))).isEmpty)
    }

    @Test func theTourStartsOnItsFirstMapWithTheRemoteConsole() {
        #expect(MapTour.arguments(first: "de_dust2") == "-netconport 29016 +map de_dust2")
        #expect(MapTour.minutes(0) == 1)
        #expect(MapTour.minutes(1) == 2)
        #expect((15...25).contains(MapTour.minutes(16)))
    }

    @Test func eachMapFiresEveryWeaponAndThrowsEveryGrenade() {
        let commands = MapTour.actions.map(\.command)
        #expect(commands.first == "jointeam 3 1")
        for weapon in MapTour.weapons + MapTour.grenades {
            #expect(commands.contains("give weapon_\(weapon)"))
            #expect(commands.contains("use weapon_\(weapon)"))
        }
        #expect(commands.filter { $0 == "+attack" }.count == MapTour.weapons.count + MapTour.grenades.count)
        #expect(commands.filter { $0 == "-attack" }.count == commands.filter { $0 == "+attack" }.count)
    }

    @Test func theConsoleLogIsReadAfterAPoint() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ConsoleLog(url: root.appendingPathComponent("console.log"))
        #expect(log.end() == 0)
        #expect(!log.contains(ConsoleLog.inGame, after: 0))
        try Data("ChangeGameUIState: CSGO_GAME_UI_STATE_LOADINGSCREEN -> CSGO_GAME_UI_STATE_INGAME\n".utf8).write(to: log.url)
        let mark = log.end()
        #expect(log.contains(ConsoleLog.inGame, after: 0))
        #expect(!log.contains(ConsoleLog.inGame, after: mark))
        let handle = try FileHandle(forWritingTo: log.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("x -> CSGO_GAME_UI_STATE_INGAME\n".utf8))
        try handle.close()
        #expect(log.contains(ConsoleLog.inGame, after: mark))
        // The engine started its log again: shorter than the mark, read whole.
        try Data("-> CSGO_GAME_UI_STATE_INGAME".utf8).write(to: log.url)
        #expect(log.contains(ConsoleLog.inGame, after: mark))
    }

    @Test func aCommandReachesTheConsoleOrSaysNothingListens() throws {
        // A listener of its own, on another port than a game's.
        let port: UInt16 = 29_461
        let server = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(server) }
        var yes: Int32 = 1
        setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0)
        listen(server, 1)
        #expect(EngineConsole.send("map de_dust2", port: port))
        let client = accept(server, nil, nil)
        defer { close(client) }
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = read(client, &buffer, buffer.count)
        #expect(String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self) == "map de_dust2\n")
        #expect(!EngineConsole.send("quit", port: 29_462))
    }
}

struct ShaderDiagnosticsTests {
    @Test func theLastPipelineSummaryOfALogIsRead() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("cs2-1.log")
        try Data("""
        cs2metal: pipelines so far: 10 created, 2 times over 50 ms (0.3 s in all), the longest 200 ms
        other
        cs2metal: pipelines so far: 30 created, 3 times over 50 ms (0.5 s in all), the longest 210 ms
        """.utf8).write(to: log)
        #expect(HostTools.lastPipelineSummary(inLog: log) == "30 created, 3 times over 50 ms (0.5 s in all), the longest 210 ms")
        #expect(HostTools.lastPipelineSummary(inLog: root.appendingPathComponent("none")) == nil)
    }

    @Test func theRecordSizeCountsItsDatabasesOnly() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = Layout(home: root)
        try FileManager.default.createDirectory(at: layout.pipelines, withIntermediateDirectories: true)
        try Data(count: 100).write(to: layout.pipelines.appendingPathComponent("cs2.0123456789abcdef.foz"))
        try Data(count: 20).write(to: layout.pipelines.appendingPathComponent("cs2.0123456789abcdef.1.foz"))
        try Data(count: 7).write(to: layout.pipelines.appendingPathComponent("warm.json"))
        #expect(HostTools.recordSize(layout) == 120)
    }
}
