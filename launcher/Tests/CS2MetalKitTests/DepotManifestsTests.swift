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
        [ -f "$cache/2347770_22.manifest" ] || { echo "Error! App '730' state is 0x6 after update job."; exit 0; }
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
}
