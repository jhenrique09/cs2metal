import Foundation

/// Valve's text key-value format, as in an app manifest (`appmanifest_730.acf`)
/// and steamcmd's `app_info_print`: quoted keys, each followed by a quoted
/// value or a braced block of more keys.
public indirect enum KeyValues: Equatable, Sendable {
    case string(String)
    case object([(key: String, value: KeyValues)])

    public static func == (lhs: KeyValues, rhs: KeyValues) -> Bool {
        switch (lhs, rhs) {
        case let (.string(a), .string(b)): return a == b
        case let (.object(a), .object(b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        default: return false
        }
    }

    /// The value of the first key of that name, ignoring case, as Steam does.
    public subscript(key: String) -> KeyValues? {
        guard case let .object(entries) = self else { return nil }
        return entries.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    /// The value at a path of keys.
    public func value(at path: [String]) -> KeyValues? {
        path.reduce(Optional(self)) { $0?[$1] }
    }

    public var string: String? {
        if case let .string(s) = self { return s }
        return nil
    }

    public enum ParseError: Error, Equatable {
        case unexpectedEnd
        case unexpected(String)
    }

    /// Parses a document: a sequence of keys at the top level, read as one object.
    public static func parse(_ text: String) throws -> KeyValues {
        var tokens = Tokenizer(text)
        let entries = try parseEntries(&tokens, closing: false)
        return .object(entries)
    }

    private static func parseEntries(_ tokens: inout Tokenizer, closing: Bool) throws -> [(key: String, value: KeyValues)] {
        var entries: [(key: String, value: KeyValues)] = []
        while true {
            guard let token = tokens.next() else {
                if closing { throw ParseError.unexpectedEnd }
                return entries
            }
            switch token {
            case .close:
                if closing { return entries }
                throw ParseError.unexpected("}")
            case .open:
                throw ParseError.unexpected("{")
            case let .text(key):
                guard let value = tokens.next() else { throw ParseError.unexpectedEnd }
                switch value {
                case let .text(s): entries.append((key, .string(s)))
                case .open: entries.append((key, .object(try parseEntries(&tokens, closing: true))))
                case .close: throw ParseError.unexpected("}")
                }
            }
        }
    }

    private enum Token { case text(String), open, close }

    private struct Tokenizer {
        let scalars: [Character]
        var at = 0

        init(_ text: String) { scalars = Array(text) }

        mutating func next() -> Token? {
            while at < scalars.count {
                let c = scalars[at]
                if c.isWhitespace { at += 1; continue }
                if c == "/", at + 1 < scalars.count, scalars[at + 1] == "/" {
                    while at < scalars.count, scalars[at] != "\n" { at += 1 }
                    continue
                }
                break
            }
            guard at < scalars.count else { return nil }
            let c = scalars[at]
            if c == "{" { at += 1; return .open }
            if c == "}" { at += 1; return .close }
            if c == "\"" {
                at += 1
                var out = ""
                while at < scalars.count, scalars[at] != "\"" {
                    if scalars[at] == "\\", at + 1 < scalars.count {
                        at += 1
                        switch scalars[at] {
                        case "n": out.append("\n")
                        case "t": out.append("\t")
                        default: out.append(scalars[at])
                        }
                    } else {
                        out.append(scalars[at])
                    }
                    at += 1
                }
                at += 1
                return .text(out)
            }
            var out = ""
            while at < scalars.count, !scalars[at].isWhitespace, scalars[at] != "{", scalars[at] != "}", scalars[at] != "\"" {
                out.append(scalars[at])
                at += 1
            }
            return .text(out)
        }
    }
}

/// What steamcmd and its app manifest say about the game's build.
public enum GameBuild {
    /// The installed build, from the app manifest steamcmd keeps.
    public static func installed(manifest: URL) -> String? {
        guard let text = try? String(contentsOf: manifest, encoding: .utf8),
              let doc = try? KeyValues.parse(text) else { return nil }
        return doc.value(at: ["AppState", "buildid"])?.string
    }

    /// The build on the public branch, from steamcmd's `app_info_print` output,
    /// which carries console chatter before and after the app's block.
    public static func offered(appInfo output: String, app: Int = SteamApp.id) -> String? {
        let lines = output.components(separatedBy: .newlines)
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "\"\(app)\"" }) else {
            return nil
        }
        // The block ends where its braces balance.
        var depth = 0
        var block: [String] = []
        for line in lines[start...] {
            block.append(line)
            depth += line.filter { $0 == "{" }.count
            depth -= line.filter { $0 == "}" }.count
            if depth == 0, block.count > 1 { break }
        }
        guard let doc = try? KeyValues.parse(block.joined(separator: "\n")) else { return nil }
        let id = doc.value(at: ["\(app)", "depots", "branches", "public", "buildid"])?.string
        return id.flatMap { $0.allSatisfy(\.isNumber) && !$0.isEmpty ? $0 : nil }
    }
}
