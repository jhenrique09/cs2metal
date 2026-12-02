import Foundation

/// The manifests of the installed build's depots: the lists of the game's
/// files that steamcmd keeps in Steam's `depotcache` folder, one
/// `<depot>_<manifest>.manifest` per depot.
///
/// An update compares the installed build's manifests with the new build's.
/// When the installed ones are gone from `depotcache` (a cleaned download
/// cache, a cleaning app), steamcmd asks Steam for them again, and Steam
/// grants the anonymous account only the public build's: the update stops
/// with "Failed to get manifest request code, 'Access Denied'", and no repair
/// gets past it (issue #7). So the app keeps its own copy of the installed
/// build's manifests, outside Steam's folder, and puts back the ones
/// `depotcache` lacks before steamcmd runs (docs/DEPOT_MANIFESTS_DECISION.md).
public struct DepotManifests: Sendable {
    /// Steam's `depotcache` folder (SteamPaths.depotCache).
    public let depotCache: URL
    /// The app's copy (Layout.depotManifests).
    public let store: URL

    public init(depotCache: URL, store: URL) {
        self.depotCache = depotCache
        self.store = store
    }

    /// The file names of the installed build's manifests, from steamcmd's app
    /// manifest (`InstalledDepots`). Entries that are not plain numbers are
    /// skipped, so that a name never leaves the folder.
    public static func installed(appManifest: URL) -> [String] {
        guard let text = try? String(contentsOf: appManifest, encoding: .utf8),
              let doc = try? KeyValues.parse(text),
              case let .object(depots)? = doc.value(at: ["AppState", "InstalledDepots"]) else { return [] }
        return depots.compactMap { depot, entry in
            guard let manifest = entry["manifest"]?.string, isNumber(depot), isNumber(manifest) else { return nil }
            return "\(depot)_\(manifest).manifest"
        }
    }

    static func isNumber(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } }

    /// After steamcmd finished well: copies the installed build's manifests
    /// from `depotcache` into the store, and removes from the store those of
    /// builds no longer installed. The names copied.
    @discardableResult
    public func keep(appManifest: URL) -> [String] {
        let wanted = Self.installed(appManifest: appManifest)
        guard !wanted.isEmpty else { return [] }
        let fm = FileManager.default
        try? fm.createDirectory(at: store, withIntermediateDirectories: true)
        var copied: [String] = []
        for name in wanted {
            let source = depotCache.appendingPathComponent(name)
            let target = store.appendingPathComponent(name)
            guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: target.path) else { continue }
            if Self.copy(source, to: target) { copied.append(name) }
        }
        // Only once every installed manifest is in the store are the others
        // removed: a build half kept keeps the copy it had.
        if wanted.allSatisfy({ fm.fileExists(atPath: store.appendingPathComponent($0).path) }) {
            for name in (try? fm.contentsOfDirectory(atPath: store.path)) ?? []
            where name.hasSuffix(".manifest") && !wanted.contains(name) {
                try? fm.removeItem(at: store.appendingPathComponent(name))
            }
        }
        return copied
    }

    /// Before steamcmd runs: copies into `depotcache` the installed build's
    /// manifests it lacks and the store holds. The names put back.
    @discardableResult
    public func restore(appManifest: URL) -> [String] {
        let fm = FileManager.default
        var restored: [String] = []
        for name in Self.installed(appManifest: appManifest) {
            let source = store.appendingPathComponent(name)
            let target = depotCache.appendingPathComponent(name)
            guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: target.path) else { continue }
            try? fm.createDirectory(at: depotCache, withIntermediateDirectories: true)
            if Self.copy(source, to: target) { restored.append(name) }
        }
        return restored
    }

    /// Copies through a temporary name, so that a reader never sees half a
    /// manifest.
    static func copy(_ source: URL, to target: URL) -> Bool {
        let fm = FileManager.default
        let partial = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).partial")
        try? fm.removeItem(at: partial)
        do {
            try fm.copyItem(at: source, to: partial)
            try fm.moveItem(at: partial, to: target)
            return true
        } catch {
            try? fm.removeItem(at: partial)
            return false
        }
    }
}
