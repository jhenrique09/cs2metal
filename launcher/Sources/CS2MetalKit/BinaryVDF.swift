import Foundation

/// Steam's binary key-value format, as in `userdata/<account>/config/shortcuts.vdf`:
/// a nested map of strings and 32-bit integers. The order of keys is kept, so a
/// file read and written again without changes is the same bytes.
public indirect enum BinaryVDF: Equatable, Sendable {
    case map([Entry])
    case string(String)
    case int(Int32)

    public struct Entry: Equatable, Sendable {
        public var key: String
        public var value: BinaryVDF
        public init(_ key: String, _ value: BinaryVDF) {
            self.key = key
            self.value = value
        }
    }

    public enum FormatError: Error, Equatable, CustomStringConvertible {
        case truncated
        case unknownType(UInt8)
        case trailingData

        public var description: String {
            switch self {
            case .truncated: return "the file ends inside an entry"
            case let .unknownType(t): return String(format: "unknown value type 0x%02x", t)
            case .trailingData: return "data after the end of the top-level map"
            }
        }
    }

    private static let mapType: UInt8 = 0x00, stringType: UInt8 = 0x01, intType: UInt8 = 0x02, endType: UInt8 = 0x08

    /// The file's top-level map.
    public static func parse(_ data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        var at = 0
        let entries = try readMap(bytes, &at)
        guard at == bytes.count else { throw FormatError.trailingData }
        return entries
    }

    public static func serialize(_ entries: [Entry]) -> Data {
        var out = [UInt8]()
        writeMap(entries, into: &out)
        return Data(out)
    }

    private static func readText(_ bytes: [UInt8], _ at: inout Int) throws -> String {
        guard let end = bytes[at...].firstIndex(of: 0) else { throw FormatError.truncated }
        let text = String(decoding: bytes[at..<end], as: UTF8.self)
        at = end + 1
        return text
    }

    private static func readMap(_ bytes: [UInt8], _ at: inout Int) throws -> [Entry] {
        var entries: [Entry] = []
        while true {
            guard at < bytes.count else { throw FormatError.truncated }
            let type = bytes[at]
            at += 1
            if type == endType { return entries }
            let key = try readText(bytes, &at)
            switch type {
            case mapType: entries.append(Entry(key, .map(try readMap(bytes, &at))))
            case stringType: entries.append(Entry(key, .string(try readText(bytes, &at))))
            case intType:
                guard at + 4 <= bytes.count else { throw FormatError.truncated }
                let value = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
                entries.append(Entry(key, .int(Int32(bitPattern: value))))
                at += 4
            default: throw FormatError.unknownType(type)
            }
        }
    }

    private static func writeMap(_ entries: [Entry], into out: inout [UInt8]) {
        for entry in entries {
            switch entry.value {
            case let .map(inner):
                out.append(mapType); out += Array(entry.key.utf8); out.append(0)
                writeMap(inner, into: &out)
            case let .string(s):
                out.append(stringType); out += Array(entry.key.utf8); out.append(0)
                out += Array(s.utf8); out.append(0)
            case let .int(i):
                out.append(intType); out += Array(entry.key.utf8); out.append(0)
                let u = UInt32(bitPattern: i)
                out += [UInt8(u & 0xff), UInt8(u >> 8 & 0xff), UInt8(u >> 16 & 0xff), UInt8(u >> 24 & 0xff)]
            }
        }
        out.append(endType)
    }
}

/// Steam's list of non-Steam games: the port of tools/steam_shortcuts.py, so
/// that the app needs no Python. Steam reads `shortcuts.vdf` when it starts
/// and writes it when it quits, so Steam must not be running while it changes.
/// This is the one place where cs2metal changes a file of Steam's, by the
/// owner's decision of 27 November 2026 (docs/STEAM_SHORTCUT_DECISION.md).
public enum SteamShortcuts {
    /// The id Steam derives for a shortcut: a CRC-32 of the program and the
    /// name with the top bit set.
    public static func shortcutID(name: String, exe: String) -> Int32 {
        Int32(bitPattern: CRC32.checksum(Array((exe + name).utf8)) | 0x8000_0000)
    }

    /// Adds the program, or brings the entry that already names it, or one of
    /// the programs in `replacing`, up to date: an entry for an earlier way of
    /// starting the same program becomes this one rather than a second.
    /// True if anything changed.
    public static func add(to entries: inout [BinaryVDF.Entry], name: String, exe: String, icon: String,
                           launchOptions: String = "", replacing: [String] = []) -> Bool {
        let quoted = "\"\(exe)\""
        let matches = Set([quoted] + replacing.map { "\"\($0)\"" })
        let directory = (exe as NSString).deletingLastPathComponent
        let topIndex: Int
        if let i = entries.firstIndex(where: { $0.key.lowercased() == "shortcuts" }) {
            topIndex = i
        } else {
            entries.append(.init("shortcuts", .map([])))
            topIndex = entries.count - 1
        }
        guard case var .map(shortcuts) = entries[topIndex].value else { return false }
        defer { entries[topIndex].value = .map(shortcuts) }

        for (i, entry) in shortcuts.enumerated() {
            guard case var .map(fields) = entry.value, case let .string(current)? = field(fields, "Exe"),
                  matches.contains(current) else { continue }
            var changed = false
            var updates = [("AppName", name), ("icon", icon), ("LaunchOptions", launchOptions)]
            if current != quoted {
                updates += [("Exe", quoted), ("StartDir", "\"\(directory)/\"")]
                if let at = fields.firstIndex(where: { $0.key.lowercased() == "appid" }) {
                    fields[at].value = .int(shortcutID(name: name, exe: quoted))
                }
            }
            for (key, value) in updates {
                if let at = fields.firstIndex(where: { $0.key.lowercased() == key.lowercased() }) {
                    if fields[at].value != .string(value) {
                        fields[at].value = .string(value)
                        changed = true
                    }
                } else {
                    fields.append(.init(key, .string(value)))
                    changed = true
                }
            }
            shortcuts[i].value = .map(fields)
            return changed
        }
        var index = 0
        while shortcuts.contains(where: { $0.key == String(index) }) { index += 1 }
        shortcuts.append(.init(String(index), .map([
            .init("appid", .int(shortcutID(name: name, exe: quoted))),
            .init("AppName", .string(name)),
            .init("Exe", .string(quoted)),
            .init("StartDir", .string("\"\(directory)/\"")),
            .init("icon", .string(icon)),
            .init("ShortcutPath", .string("")),
            .init("LaunchOptions", .string(launchOptions)),
            .init("IsHidden", .int(0)),
            .init("AllowDesktopConfig", .int(1)),
            .init("AllowOverlay", .int(1)),
            .init("OpenVR", .int(0)),
            .init("Devkit", .int(0)),
            .init("DevkitGameID", .string("")),
            .init("DevkitOverrideAppID", .int(0)),
            .init("LastPlayTime", .int(0)),
            .init("FlatpakAppID", .string("")),
            .init("tags", .map([])),
        ])))
        return true
    }

    /// Whether some account on this Mac already lists the program.
    public static func isListed(userdata: URL, exe: String) -> Bool {
        accountDirectories(userdata).contains { account in
            let file = account.appendingPathComponent("config/shortcuts.vdf")
            guard let data = try? Data(contentsOf: file), let entries = try? BinaryVDF.parse(data),
                  case let .map(shortcuts)? = entries.first(where: { $0.key.lowercased() == "shortcuts" })?.value
            else { return false }
            return shortcuts.contains {
                if case let .map(fields) = $0.value { return field(fields, "Exe") == .string("\"\(exe)\"") }
                return false
            }
        }
    }

    /// Adds the program for every Steam account on this Mac that has signed in.
    /// The file is copied once, to `shortcuts.vdf.before-cs2metal`, and written
    /// beside its place and renamed. Returns the accounts whose list changed.
    public static func addToAccounts(userdata: URL, name: String, exe: String, icon: String,
                                     launchOptions: String = "", replacing: [String] = []) throws -> [String] {
        var changed: [String] = []
        let fm = FileManager.default
        for account in accountDirectories(userdata) {
            let config = account.appendingPathComponent("config", isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: config.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let file = config.appendingPathComponent("shortcuts.vdf")
            var entries: [BinaryVDF.Entry] = []
            if fm.fileExists(atPath: file.path) {
                entries = try BinaryVDF.parse(try Data(contentsOf: file))
            }
            guard add(to: &entries, name: name, exe: exe, icon: icon, launchOptions: launchOptions,
                      replacing: replacing) else { continue }
            if fm.fileExists(atPath: file.path) {
                let backup = config.appendingPathComponent("shortcuts.vdf.before-cs2metal")
                if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: file, to: backup) }
            }
            let new = config.appendingPathComponent("shortcuts.vdf.cs2metal-new")
            try BinaryVDF.serialize(entries).write(to: new)
            if fm.fileExists(atPath: file.path) {
                _ = try fm.replaceItemAt(file, withItemAt: new)
            } else {
                try fm.moveItem(at: new, to: file)
            }
            changed.append(account.lastPathComponent)
        }
        return changed
    }

    /// The directories of accounts that have signed in on this Mac: numeric
    /// names other than 0.
    public static func accountDirectories(_ userdata: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: userdata.path)) ?? []
        return names.filter { !$0.isEmpty && $0 != "0" && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
            .sorted()
            .map { userdata.appendingPathComponent($0, isDirectory: true) }
    }

    private static func field(_ fields: [BinaryVDF.Entry], _ name: String) -> BinaryVDF? {
        fields.first { $0.key.lowercased() == name.lowercased() }?.value
    }
}

/// The CRC-32 of zlib and PNG.
public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
