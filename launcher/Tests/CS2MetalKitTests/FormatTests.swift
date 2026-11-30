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
        #expect(plan.hostApp.path == "/Applications/CS2 Metal.app/Contents/Helpers/cs2metal.app")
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
        #expect(runtime.isInstalled)
        #expect(Installation(layout: layout).runtime)
    }

    @Test func tarIncludesEachLibraryAndTheFileItsLinkNames() {
        let patterns = SteamRuntime.extractPatterns
        #expect(patterns.count == SteamRuntime.libraries.count * 2)
        #expect(patterns.contains("*/x86_64-linux-gnu/libuuid.so.1*"))
        #expect(patterns.contains("*/x86_64-linux-gnu/libstdc++.so.6*"))
    }
}
