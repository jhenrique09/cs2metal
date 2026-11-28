import AppKit
import Foundation

/// What this Mac has of what the game needs.
public enum SystemCheck {
    public static var isAppleSilicon: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    public static let minimumSystem = OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)

    public static var systemIsSupported: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(minimumSystem)
    }

    public static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)" : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// The Mac's model name, such as "Apple M1 Max".
    public static var chip: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    /// Whether Rosetta 2 runs x86-64 programs here.
    public static var rosettaInstalled: Bool {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/arch")
        probe.arguments = ["-x86_64", "/usr/bin/true"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        guard (try? probe.run()) != nil else { return false }
        probe.waitUntilExit()
        return probe.terminationStatus == 0
    }

    /// Installs Rosetta 2 with Apple's own tool. macOS asks for an
    /// administrator's password.
    public static func installRosetta() async throws {
        let script = "do shell script \"/usr/sbin/softwareupdate --install-rosetta --agree-to-license\" with administrator privileges"
        try await Task.detached {
            var error: NSDictionary?
            guard let apple = NSAppleScript(source: script) else { return }
            apple.executeAndReturnError(&error)
            if let error {
                throw SetupError.host(error[NSAppleScript.errorMessage] as? String ?? "softwareupdate failed")
            }
        }.value
    }

    /// Free space on the volume that holds `url` (or its nearest existing parent).
    public static func freeSpace(at url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                         .volumeAvailableCapacityKey])
        // External volumes may not report the "important usage" figure.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// Where the app runs from: a disk image, or a random read-only copy macOS
    /// made because the app came from the internet and was never moved.
    public enum Placement: Equatable, Sendable { case installed, diskImage, translocated }

    public static func placement(of app: URL = Bundle.main.bundleURL) -> Placement {
        let path = app.path
        if path.contains("/AppTranslocation/") { return .translocated }
        if path.hasPrefix("/Volumes/") {
            let values = try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeIsInternalKey])
            if values?.volumeIsReadOnly == true { return .diskImage }
        }
        return .installed
    }

    /// Copies the app into Applications, without the quarantine mark macOS put on
    /// the download, and returns the copy.
    public static func moveToApplications(app: URL = Bundle.main.bundleURL) async throws -> URL {
        let shared = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let folder = FileManager.default.isWritableFile(atPath: shared.path) ? shared
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(app.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.trashItem(at: target, resultingItemURL: nil)
        }
        try await ProcessRunner.check(URL(fileURLWithPath: "/usr/bin/ditto"), [app.path, target.path])
        _ = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xattr"), ["-dr", "com.apple.quarantine", target.path])
        return target
    }
}
