import AppKit
import Foundation

/// A version as releases are tagged: `v1.2.3` or `1.2.3`, with an optional
/// pre-release part (`1.2.3-beta.2`), compared as semantic versioning does.
public struct SemanticVersion: Comparable, CustomStringConvertible, Sendable {
    public let numbers: [Int]
    public let prerelease: [String]

    public init?(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        if let plus = t.firstIndex(of: "+") { t = String(t[..<plus]) }
        let parts = t.split(separator: "-", maxSplits: 1)
        guard let core = parts.first else { return nil }
        let numbers = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !numbers.isEmpty, numbers.count <= 4, numbers.allSatisfy({ $0 != nil }) else { return nil }
        self.numbers = numbers.compactMap { $0 }
        prerelease = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
    }

    public var description: String {
        numbers.map(String.init).joined(separator: ".") + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        let count = max(a.numbers.count, b.numbers.count, 3)
        for i in 0..<count {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        // A pre-release comes before its release.
        if a.prerelease.isEmpty != b.prerelease.isEmpty { return !a.prerelease.isEmpty }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (.some, nil): return true
            case (nil, .some): return false
            default: return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }

    public static func == (a: SemanticVersion, b: SemanticVersion) -> Bool { !(a < b) && !(b < a) }
}

/// One release of the app on GitHub.
public struct Release: Decodable, Sendable, Equatable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let prerelease: Bool
    public let draft: Bool
    public let assets: [Asset]

    public struct Asset: Decodable, Sendable, Equatable {
        public let name: String
        public let browserDownloadURL: URL
        public let size: Int64
        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }
    }

    enum CodingKeys: String, CodingKey {
        case name, body, prerelease, draft, assets
        case tagName = "tag_name"
        case htmlURL = "html_url"
    }

    public var version: SemanticVersion? { SemanticVersion(tagName) }

    /// The archive the updater installs: `CS2Metal-<version>.zip`, the app
    /// zipped by ditto.
    public var appArchive: Asset? {
        assets.first { $0.name.hasPrefix("CS2Metal-") && $0.name.hasSuffix(".zip") }
    }

    public var checksums: Asset? { assets.first { $0.name == "SHA256SUMS" } }
}

/// Asks GitHub for the newest release of the app. No account and nothing about
/// this Mac is sent: an anonymous request with the app's name as user agent.
public struct ReleaseChecker: Sendable {
    public let repository: String

    public init(repository: String) {
        self.repository = repository
    }

    public func latest(includePrereleases: Bool = false) async throws -> Release? {
        // CS2METAL_RELEASES_API replaces GitHub's address, for testing the updater
        // against a local server.
        let base = ProcessInfo.processInfo.environment["CS2METAL_RELEASES_API"]
            ?? "https://api.github.com/repos/\(repository)/releases"
        if includePrereleases {
            let data = try await Downloader.fetch(URL(string: "\(base)?per_page=10")!, accept: "application/vnd.github+json")
            let releases = try JSONDecoder().decode([Release].self, from: data)
            return releases.filter { !$0.draft && $0.version != nil }.max { $0.version! < $1.version! }
        }
        do {
            let data = try await Downloader.fetch(URL(string: "\(base)/latest")!, accept: "application/vnd.github+json")
            return try JSONDecoder().decode(Release.self, from: data)
        } catch let error as HTTPStatusError where error.status == 404 {
            // No release published yet.
            return nil
        }
    }

    /// The release to update to, if one is newer than `current` and carries
    /// an archive and its checksums.
    public func update(from current: String, includePrereleases: Bool = false) async throws -> Release? {
        guard let release = try await latest(includePrereleases: includePrereleases),
              let newer = release.version, let installed = SemanticVersion(current),
              installed < newer, release.appArchive != nil, release.checksums != nil else { return nil }
        return release
    }
}

/// Replaces this app with a newer release and starts the new one.
///
/// The archive's checksum must match the release's `SHA256SUMS`, and the app
/// inside must have this app's identifier and the release's version. If this
/// app is signed by a developer team, the new one must be signed by the same
/// team. The old app goes to the Trash, not away, so an update can be undone.
public struct SelfUpdater: Sendable {
    public let app: URL

    public init(app: URL = Bundle.main.bundleURL) {
        self.app = app
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case notWritable
        case checksum
        case wrongApp
        case signature

        public var errorDescription: String? {
            switch self {
            case .notWritable: return L("update.error.notWritable")
            case .checksum: return L("update.error.checksum")
            case .wrongApp: return L("update.error.wrongApp")
            case .signature: return L("update.error.signature")
            }
        }
    }

    public var canReplace: Bool {
        SystemCheck.placement(of: app) == .installed
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    /// Downloads, checks, and puts the release in place; returns the new app.
    public func install(_ release: Release, progress: Downloader.Progress? = nil) async throws -> URL {
        guard canReplace else { throw Failure.notWritable }
        guard let archive = release.appArchive, let sumsAsset = release.checksums else { throw Failure.wrongApp }
        let fm = FileManager.default
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: work) }

        let sums = String(decoding: try await Downloader.fetch(sumsAsset.browserDownloadURL), as: UTF8.self)
        guard let expected = Checksum.expected(in: sums, for: archive.name) else { throw Failure.checksum }
        let zip = work.appendingPathComponent(archive.name)
        try await Downloader.download(archive.browserDownloadURL, to: zip, progress: progress)
        guard try Checksum.sha256(of: zip) == expected else { throw Failure.checksum }

        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try await ProcessRunner.check(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, unpacked.path])
        guard let new = try fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }),
            let info = Bundle(url: new)?.infoDictionary,
            info["CFBundleIdentifier"] as? String == Bundle(url: app)?.bundleIdentifier,
            let version = (info["CFBundleShortVersionString"] as? String).flatMap(SemanticVersion.init),
            let wanted = release.version, version == wanted
        else { throw Failure.wrongApp }
        if let team = Signature.team(of: app) {
            guard Signature.team(of: new) == team, Signature.isValid(new) else { throw Failure.signature }
        }
        _ = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xattr"), ["-dr", "com.apple.quarantine", new.path])

        var trashed: NSURL?
        try fm.trashItem(at: app, resultingItemURL: &trashed)
        do {
            try fm.moveItem(at: new, to: app)
        } catch {
            if let trashed = trashed as URL? { try? fm.moveItem(at: trashed, to: app) }
            throw error
        }
        return app
    }

    /// Starts `app` once this process has ended, then ends this process.
    @MainActor
    public static func relaunch(_ app: URL, arguments: [String] = []) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let quoted = ([app.path] + arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open -n " + quoted[0]
            + (arguments.isEmpty ? "" : " --args " + quoted.dropFirst().joined(separator: " "))
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script]
        try? shell.run()
        NSApp.terminate(nil)
    }
}

/// The code signature of an app, through the Security framework.
public enum Signature {
    /// The developer team that signed the app, if it is signed by one (an
    /// ad-hoc signature has none).
    public static func team(of app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    public static func isValid(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
    }
}
