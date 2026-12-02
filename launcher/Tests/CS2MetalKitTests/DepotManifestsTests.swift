@testable import CS2MetalKit
import Foundation
import Testing

struct DepotManifestsTests {
    static func appManifest(_ depots: [(String, String)]) -> String {
        var text = "\"AppState\"\n{\n\t\"appid\"\t\t\"730\"\n\t\"buildid\"\t\t\"27045800\"\n\t\"InstalledDepots\"\n\t{\n"
        for (depot, manifest) in depots {
            text += "\t\t\"\(depot)\"\n\t\t{\n\t\t\t\"manifest\"\t\t\"\(manifest)\"\n\t\t\t\"size\"\t\t\"8\"\n\t\t}\n"
        }
        return text + "\t}\n}\n"
    }

    /// A data folder, a Steam folder, and a game whose app manifest lists `depots`.
    struct Tree {
        let root: URL
        let manifests: DepotManifests
        let game: URL
        var appManifest: URL { SteamCMD.appManifest(in: game) }

        init(_ depots: [(String, String)]) throws {
            root = try temporaryDirectory()
            manifests = DepotManifests(depotCache: root.appendingPathComponent("Steam/depotcache"),
                                       store: root.appendingPathComponent("data/depot-manifests"))
            game = root.appendingPathComponent("data/cs2-linux")
            try FileManager.default.createDirectory(at: appManifest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: manifests.depotCache, withIntermediateDirectories: true)
            try write(depots)
        }

        func write(_ depots: [(String, String)]) throws {
            try DepotManifestsTests.appManifest(depots).write(to: appManifest, atomically: true, encoding: .utf8)
        }

        func cache(_ name: String, _ body: String = "manifest") throws {
            try body.write(to: manifests.depotCache.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        func has(_ folder: URL, _ name: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
        }
    }

    @Test func theInstalledManifestsAreReadAndOddNamesSkipped() throws {
        let tree = try Tree([("731", "4477573526147921708"), ("2347770", "5924479096069937098"),
                             ("../x", "1"), ("2347773", "12/../3"), ("2347774", "")])
        defer { try? FileManager.default.removeItem(at: tree.root) }
        #expect(DepotManifests.installed(appManifest: tree.appManifest)
            == ["731_4477573526147921708.manifest", "2347770_5924479096069937098.manifest"])
        #expect(DepotManifests.installed(appManifest: tree.root.appendingPathComponent("none.acf")).isEmpty)
        try "\"AppState\" { \"InstalledDepots\" ".write(to: tree.appManifest, atomically: true, encoding: .utf8)
        #expect(DepotManifests.installed(appManifest: tree.appManifest).isEmpty)
    }

    @Test func aKeptCopyIsPutBackWhenSteamLosesIt() throws {
        let tree = try Tree([("731", "11"), ("2347770", "22")])
        defer { try? FileManager.default.removeItem(at: tree.root) }
        try tree.cache("731_11.manifest")
        try tree.cache("2347770_22.manifest", "old build")
        #expect(tree.manifests.keep(appManifest: tree.appManifest) == ["731_11.manifest", "2347770_22.manifest"])
        #expect(tree.manifests.keep(appManifest: tree.appManifest).isEmpty)

        // The download cache is cleaned: the copy goes back, as it was.
        try FileManager.default.removeItem(at: tree.manifests.depotCache)
        #expect(tree.manifests.restore(appManifest: tree.appManifest) == ["731_11.manifest", "2347770_22.manifest"])
        #expect(try String(contentsOf: tree.manifests.depotCache.appendingPathComponent("2347770_22.manifest"), encoding: .utf8)
            == "old build")
        // What Steam holds is never replaced.
        try tree.cache("731_11.manifest", "Steam's")
        #expect(tree.manifests.restore(appManifest: tree.appManifest).isEmpty)
        #expect(try String(contentsOf: tree.manifests.depotCache.appendingPathComponent("731_11.manifest"), encoding: .utf8)
            == "Steam's")
    }

    @Test func aNewBuildReplacesTheOldCopyOnlyOnceWhole() throws {
        let tree = try Tree([("731", "11"), ("2347770", "22")])
        defer { try? FileManager.default.removeItem(at: tree.root) }
        try tree.cache("731_11.manifest")
        try tree.cache("2347770_22.manifest")
        tree.manifests.keep(appManifest: tree.appManifest)

        // The new build's manifest for one depot is not in the cache: the old
        // copy stays.
        try tree.write([("731", "11"), ("2347770", "33")])
        #expect(tree.manifests.keep(appManifest: tree.appManifest).isEmpty)
        #expect(tree.has(tree.manifests.store, "2347770_22.manifest"))

        try tree.cache("2347770_33.manifest")
        #expect(tree.manifests.keep(appManifest: tree.appManifest) == ["2347770_33.manifest"])
        #expect(!tree.has(tree.manifests.store, "2347770_22.manifest"))
        #expect(tree.has(tree.manifests.store, "731_11.manifest"))
        let names = try FileManager.default.contentsOfDirectory(atPath: tree.manifests.store.path)
        #expect(names.sorted() == ["2347770_33.manifest", "731_11.manifest"])
    }

    @Test func steamcmdFindsTheManifestsAndTheirCopyIsKept() async throws {
        let tree = try Tree([("2347770", "22")])
        defer { try? FileManager.default.removeItem(at: tree.root) }
        try tree.cache("2347770_22.manifest")
        tree.manifests.keep(appManifest: tree.appManifest)
        try FileManager.default.removeItem(at: tree.manifests.depotCache.appendingPathComponent("2347770_22.manifest"))

        // A steamcmd that updates to manifest 33 only if the installed one is
        // in the depot cache, as the real one needs it.
        let dir = tree.root.appendingPathComponent("data/steamcmd")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        cache='\(tree.manifests.depotCache.path)'
        acf='\(tree.appManifest.path)'
        [ -f "$cache/2347770_22.manifest" ] || { echo "Error! App '730' state is 0x6 after update job."; exit 8; }
        printf 'new' > "$cache/2347770_33.manifest"
        sed 's/"22"/"33"/' "$acf" > "$acf.new" && mv "$acf.new" "$acf"
        echo "Success! App '730' fully installed."
        """
        let program = dir.appendingPathComponent("steamcmd.sh")
        try script.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)

        try await SteamCMD(directory: dir, manifests: tree.manifests).installGame(into: tree.game) { _ in }
        #expect(DepotManifests.installed(appManifest: tree.appManifest) == ["2347770_33.manifest"])
        #expect(tree.has(tree.manifests.store, "2347770_33.manifest"))
        #expect(!tree.has(tree.manifests.store, "2347770_22.manifest"))
    }

    static let refused = "CDepotDownloadMgr::BYldRequestDepotManifest(App: 730, Depot: 2347770, Manifest: 22, branch: ): Failed to get manifest request code, 'Access Denied'"

    @Test func theRefusedManifestsAreRead() {
        let log = """
        [2026-12-02 21:35:18] HTTPS (SteamCache,150) - cache9-fra2.steamcontent.com (198.18.0.132:443 / 127.0.0.1:1082, host: cache9-fra2.steamcontent.com): cache9-fra2.steamcontent.com/depot/731/manifest/11/5/1 - manifest request received 200 (OK) HTTP response
        [2026-12-02 21:35:18] \(Self.refused)
        [2026-12-02 21:35:18] \(Self.refused)
        [2026-12-02 21:35:18] AppID 730 update canceled : Failed downloading 1 manifests (No connection)
        """
        #expect(SteamContentLog.refusedManifests(in: log) == ["2347770_22.manifest"])
        #expect(SteamContentLog.refusedManifests(in: log, since: ContentLogTests.date("2026-12-02 21:36:00")).isEmpty)
        #expect(SteamContentLog.refusedManifests(in: "Depot: 1, Manifest: 2 Access Denied").isEmpty)
    }

    /// A steamcmd that, like the real one, asks Steam for the installed
    /// build's manifest when the depot cache lacks it and is refused; without
    /// its record of the installed app, it installs build 33 over the files.
    static func refusingSteamcmd(_ tree: Tree, log: URL, refused: String = "22") throws -> URL {
        let dir = tree.root.appendingPathComponent("data/steamcmd")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let line = refused == "22" ? Self.refused : Self.refused.replacingOccurrences(of: "Manifest: 22", with: "Manifest: \(refused)")
        // script(1) puts "^D" before the first line, as real steamcmd's
        // banner shows. A failed job exits with a status, as the real one
        // does: script(1) can lose the output of a program that ends at once
        // (seen on CI's runners), never its status.
        let script = """
        #!/bin/sh
        echo "Steam Console Client (c) Valve Corporation - version 1794537082"
        cache='\(tree.manifests.depotCache.path)'
        acf='\(tree.appManifest.path)'
        if [ -f "$acf" ] && [ ! -f "$cache/2347770_22.manifest" ]; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] \(line)" >> '\(log.path)'
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] AppID 730 update canceled : Failed downloading 1 manifests (No connection)" >> '\(log.path)'
            echo "Error! App '730' state is 0x6 after update job."
            exit 8
        fi
        [ -f "$acf" ] && { echo "Error! App '730' state is 0x6 after update job."; exit 8; }
        printf 'new' > "$cache/2347770_33.manifest"
        printf '%s' '\(DepotManifestsTests.appManifest([("2347770", "33")]))' > "$acf"
        echo "Success! App '730' fully installed."
        """
        let program = dir.appendingPathComponent("steamcmd.sh")
        try script.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return dir
    }

    @Test func aRefusedInstalledManifestIsWorkedAroundByCheckingEveryFile() async throws {
        let tree = try Tree([("2347770", "22")])
        defer { try? FileManager.default.removeItem(at: tree.root) }
        let log = tree.root.appendingPathComponent("Steam/logs/content_log.txt")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "".write(to: log, atomically: true, encoding: .utf8)
        let dir = try Self.refusingSteamcmd(tree, log: log)

        try await SteamCMD(directory: dir, contentLog: log, manifests: tree.manifests).installGame(into: tree.game) { _ in }
        #expect(DepotManifests.installed(appManifest: tree.appManifest) == ["2347770_33.manifest"])
        #expect(tree.has(tree.manifests.store, "appmanifest_730.acf.set-aside"))
        #expect(tree.has(tree.manifests.store, "2347770_33.manifest"))
    }

    @Test func otherRefusalsAndOtherFailuresLeaveTheRecordInPlace() async throws {
        let tree = try Tree([("2347770", "22")])
        defer { try? FileManager.default.removeItem(at: tree.root) }
        let log = tree.root.appendingPathComponent("Steam/logs/content_log.txt")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "".write(to: log, atomically: true, encoding: .utf8)
        let before = try String(contentsOf: tree.appManifest, encoding: .utf8)

        // Steam refused the new build's manifest: the record is not the cause.
        let dir = try Self.refusingSteamcmd(tree, log: log, refused: "33")
        await #expect(throws: SetupError.self) {
            try await SteamCMD(directory: dir, contentLog: log, manifests: tree.manifests).installGame(into: tree.game) { _ in }
        }
        #expect(try String(contentsOf: tree.appManifest, encoding: .utf8) == before)
        #expect(!tree.has(tree.manifests.store, "appmanifest_730.acf.set-aside"))

        // Without the content log the app cannot tell why: nothing is moved.
        let silent = try Self.refusingSteamcmd(tree, log: log)
        await #expect(throws: SetupError.self) {
            try await SteamCMD(directory: silent, manifests: tree.manifests).installGame(into: tree.game) { _ in }
        }
        #expect(try String(contentsOf: tree.appManifest, encoding: .utf8) == before)
    }
}
