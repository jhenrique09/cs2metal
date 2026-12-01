import Foundation

/// A first record of the game's pipelines: the game started offline once and
/// taken to each map of the installation, with bots, so that the record holds
/// what those maps draw before the first match on them
/// (docs/SHADER_CACHE_DECISION.md). The engine is driven through its own
/// remote console, on the loopback interface only, and quits at the end.
public enum MapTour {
    /// The engine's remote console port for the tour (`-netconport`).
    public static let port: UInt16 = 29016
    /// How long the tour stays on each map after its actions, while the
    /// smokes and fires burn and the bots play.
    public static let stay: TimeInterval = 10
    /// The weapons the player is given and fires on each map, and the
    /// grenades thrown: what they draw (view models, muzzle flashes, tracers,
    /// smoke, fire, flashes, explosions) is compiled and recorded with the map.
    public static let weapons = ["ak47", "m4a1_silencer", "awp", "deagle", "knife"]
    public static let grenades = ["smokegrenade", "flashbang", "hegrenade", "molotov", "incgrenade", "decoy"]

    /// The console commands of each map's actions, each with the seconds to
    /// wait after it. Cheats are on for the session only, which is offline.
    public static var actions: [(command: String, wait: TimeInterval)] {
        var steps: [(String, TimeInterval)] = [
            ("jointeam 3 1", 3), ("sv_cheats 1", 0.3), ("mp_warmup_pausetimer 1", 0.3), ("mp_freezetime 0", 0.3),
        ]
        for weapon in weapons {
            steps += [("give weapon_\(weapon)", 0.6), ("use weapon_\(weapon)", 0.6), ("+attack", 0.8), ("-attack", 0.6)]
        }
        for grenade in grenades {
            steps += [("give weapon_\(grenade)", 0.5), ("use weapon_\(grenade)", 1), ("+attack", 0.8), ("-attack", 2.5)]
        }
        return steps
    }
    /// How long a map may take to load before the tour goes on without it.
    public static let loadTimeout: TimeInterval = 240

    /// The maps of the installation the tour visits: the bomb and hostage
    /// maps (`de_`, `cs_`), by name.
    public static func maps(in layout: Layout) -> [String] {
        let directory = layout.game.appendingPathComponent("game/csgo/maps", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap(mapName).sorted()
    }

    /// "de_dust2.vpk" is de_dust2; the maps' other files are not maps.
    public static func mapName(_ file: String) -> String? {
        guard let match = file.wholeMatch(of: /((?:de|cs)_[a-z0-9]+)\.vpk/) else { return nil }
        return String(match.1)
    }

    /// The engine options that start the tour on its first map.
    public static func arguments(first: String) -> String {
        "-netconport \(port) +map \(first)"
    }

    /// Whether a record of the game's pipelines holds anything yet.
    public static func recorded(in layout: Layout) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: layout.pipelines.path)) ?? []
        return names.contains { $0.hasPrefix("cs2.") && $0.hasSuffix(".foz") }
    }

    /// About how long a tour of `count` maps takes, in minutes.
    public static func minutes(_ count: Int) -> Int {
        // A map loads in about 25 s at the start and 5 to 10 s after (three
        // maps took 121 s on an M1 Max, 30 November 2026), then its actions.
        let perMap = stay + 12 + actions.reduce(0) { $0 + $1.wait }
        return max(1, Int(((Double(count) * perMap + 20) / 60).rounded(.up)))
    }
}

/// The engine's remote console (`-netconport`): one command per connection.
public enum EngineConsole {
    /// Sends one command line; false if nothing listens.
    @discardableResult
    public static func send(_ command: String, port: UInt16 = MapTour.port) -> Bool {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return false }
        let line = Array((command + "\n").utf8)
        return line.withUnsafeBytes { write(socket, $0.baseAddress, $0.count) } == line.count
    }
}

/// Reads what the engine appends to its console log after a point.
public struct ConsoleLog: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The log's size now: the point to read after.
    public func end() -> UInt64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
    }

    /// Whether the text after `offset` holds `needle`. A log the engine
    /// started again, shorter than the offset, is read from its start.
    public func contains(_ needle: String, after offset: UInt64) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: offset <= size ? offset : 0)
        guard let data = try? handle.readToEnd() else { return false }
        return String(decoding: data, as: UTF8.self).contains(needle)
    }

    /// The line the engine writes when the player is in a map.
    public static let inGame = "-> CSGO_GAME_UI_STATE_INGAME"
}
