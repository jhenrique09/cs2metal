import Foundation

/// Steam's content log, `logs/content_log.txt` in Steam's folder. On macOS
/// steamcmd keeps its logs in the same folder as Steam for macOS, and this is
/// where it says why an update job ended: steamcmd itself only prints the
/// state the app was left in ("state is 0x6 after update job").
public enum SteamContentLog {
    /// One line about the game, without its time stamp.
    public struct Entry: Equatable, Sendable {
        public let time: Date?
        public let text: String
    }

    /// At most this much of the end of the log is read: it grows for as long as
    /// Steam is installed.
    public static let tailBytes = 256 * 1024

    /// The lines about the game (`AppID 730 ...`, `App 730 ...`), oldest first.
    public static func entries(in text: String, app: Int = SteamApp.id) -> [Entry] {
        let markers = ["AppID \(app) ", "App \(app) "]
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var found: [Entry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            var time: Date?
            var rest = Substring(line)
            if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                time = format.date(from: String(line[line.index(after: line.startIndex)..<close]))
                rest = line[line.index(after: close)...]
            }
            let body = rest.trimmingCharacters(in: .whitespaces)
            guard markers.contains(where: { body.hasPrefix($0) }) else { continue }
            found.append(Entry(time: time, text: body))
        }
        return found
    }

    /// The line that best says why the game's update did not finish, among the
    /// lines written at or after `since`: the last cancelled update, failure,
    /// or Steam holding updates back; failing those, the last job that ended
    /// with an error. The job's end ("removed from schedule (result No
    /// connection)") follows its cause and says less of it. Nil when the log
    /// says nothing of the kind.
    public static func reason(in text: String, since: Date? = nil, app: Int = SteamApp.id) -> String? {
        let recent = entries(in: text, app: app).filter { entry in
            guard let since else { return true }
            // A line without a time cannot be placed; one second of slack for
            // the log's whole-second stamps.
            return entry.time.map { $0 >= since.addingTimeInterval(-1) } ?? false
        }
        return (recent.last(where: { isCause($0.text) }) ?? recent.last(where: { isReason($0.text) }))?.text
    }

    /// A line that names why the update stopped, not only that it did.
    static func isCause(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("update canceled") || t.contains("update cancelled") || t.contains("updates disabled")
            || t.contains("failed")
    }

    static func isReason(_ text: String) -> Bool {
        let t = text.lowercased()
        if isCause(text) { return true }
        if t.contains("removed from schedule"), let range = t.range(of: "(result ") {
            return !t[range.upperBound...].hasPrefix("no error")
        }
        return t.contains("error") && !t.contains("no error")
    }

    /// The end of the log at `url`, or nil if it cannot be read.
    public static func tail(of url: URL, bytes: Int = tailBytes) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
