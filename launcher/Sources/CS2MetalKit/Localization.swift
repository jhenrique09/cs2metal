import Foundation

/// The languages the app speaks. English is the default and the fallback for
/// any string a translation lacks.
public enum AppLanguage: String, CaseIterable, Sendable, Codable {
    case system
    case english = "en"
    case portuguese = "pt-BR"

    /// The table to read: the system's first preferred language the app has.
    public func resolved(preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        guard self == .system else { return self }
        for language in preferred {
            let code = language.lowercased()
            if code.hasPrefix("pt") { return .portuguese }
            if code.hasPrefix("en") { return .english }
        }
        return .english
    }

    /// The language's name in itself, as a language menu shows it.
    public var nativeName: String {
        switch self {
        case .system: return L("language.system")
        case .english: return "English"
        case .portuguese: return "Português (Brasil)"
        }
    }

    public var locale: Locale { Locale(identifier: resolved().rawValue) }
}

/// Reads the app's string tables, `<lang>.lproj/Localizable.strings`, for the
/// language chosen in the app (which may differ from the system's).
public final class Localizer: @unchecked Sendable {
    public static let shared = Localizer()

    private let lock = NSLock()
    private var tables: [AppLanguage: [String: String]] = [:]
    private var current: AppLanguage = .english
    private var directory: URL?

    public init() {}

    /// Where the `.lproj` directories are: the app's resources, or
    /// `CS2METAL_STRINGS` for tests and development builds.
    public func configure(resources: URL?, language: AppLanguage) {
        lock.lock()
        directory = ProcessInfo.processInfo.environment["CS2METAL_STRINGS"].map { URL(fileURLWithPath: $0) }
            ?? resources
        tables = [:]
        current = language.resolved()
        lock.unlock()
    }

    public var language: AppLanguage {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func setLanguage(_ language: AppLanguage) {
        lock.lock()
        current = language.resolved()
        lock.unlock()
    }

    public func string(_ key: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let s = table(current)[key] { return s }
        if let s = table(.english)[key] { return s }
        return key
    }

    public static func load(_ file: URL) -> [String: String] {
        (NSDictionary(contentsOf: file) as? [String: String]) ?? [:]
    }

    private func table(_ language: AppLanguage) -> [String: String] {
        if let t = tables[language] { return t }
        let t = directory.map { Self.load($0.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings")) } ?? [:]
        tables[language] = t
        return t
    }
}

/// The string for `key` in the app's language, formatted with `arguments`.
public func L(_ key: String, _ arguments: CVarArg...) -> String {
    let format = Localizer.shared.string(key)
    guard !arguments.isEmpty else { return format }
    return String(format: format, locale: Localizer.shared.language.locale, arguments: arguments)
}

public extension Engine {
    var displayName: String { L(self == .native ? "engine.native" : "engine.rosetta") }
    var summary: String { L(self == .native ? "engine.native.summary" : "engine.rosetta.summary") }
}

public enum ByteFormat {
    /// Bytes in decimal units (as Finder counts them), in the app's language.
    public static func string(_ bytes: Int64) -> String {
        let units: [(Double, String)] = [(1e12, "TB"), (1e9, "GB"), (1e6, "MB"), (1e3, "KB")]
        let value = Double(bytes)
        let (scale, unit) = units.first { value >= $0.0 } ?? (1, "B")
        let formatter = NumberFormatter()
        formatter.locale = Localizer.shared.language.locale
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = scale >= 1e9 && value / scale < 100 ? 1 : 0
        formatter.minimumFractionDigits = formatter.maximumFractionDigits
        return "\(formatter.string(from: NSNumber(value: value / scale)) ?? "\(value / scale)") \(unit)"
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        L("format.rate", string(Int64(bytesPerSecond)))
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : seconds >= 60 ? [.minute] : [.second]
        formatter.maximumUnitCount = 2
        var calendar = Calendar.current
        calendar.locale = Localizer.shared.language.locale
        formatter.calendar = calendar
        return formatter.string(from: max(seconds, 1)) ?? ""
    }
}

public enum AppVersion {
    /// The app's version, `CFBundleShortVersionString`, or 0 outside a bundle.
    public static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// The commit the app was built from, if the packaging script recorded it.
    public static var commit: String? {
        Bundle.main.object(forInfoDictionaryKey: "CS2MetalCommit") as? String
    }

    /// The GitHub repository whose releases update the app, `owner/name`.
    public static var repository: String? {
        let value = ProcessInfo.processInfo.environment["CS2METAL_REPOSITORY"]
            ?? Bundle.main.object(forInfoDictionaryKey: "CS2MetalRepository") as? String
        return value.flatMap { $0.contains("/") ? $0 : nil }
    }
}
