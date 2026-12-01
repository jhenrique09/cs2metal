import CS2MetalKit
import Foundation
import Observation

/// What the person chose, kept in the app's defaults.
@MainActor @Observable
final class Preferences {
    private let defaults: UserDefaults

    var language: AppLanguage { didSet { defaults.set(language.rawValue, forKey: "language") } }
    var online: Bool { didSet { defaults.set(online, forKey: "online") } }
    /// The person read what online play risks and chose it.
    var acceptedOnlineRisk: Bool { didSet { defaults.set(acceptedOnlineRisk, forKey: "acceptedOnlineRisk") } }
    var launchOptions: String { didSet { defaults.set(launchOptions, forKey: "launchOptions") } }
    var overlay: Bool { didSet { defaults.set(overlay, forKey: "overlay") } }
    var autoUpdateApp: Bool { didSet { defaults.set(autoUpdateApp, forKey: "autoUpdateApp") } }
    var prereleases: Bool { didSet { defaults.set(prereleases, forKey: "prereleases") } }
    /// Pipelines Metal must compile do not hold the frame (docs/ASYNC_PIPELINES_DECISION.md).
    var asyncPipelines: Bool { didSet { defaults.set(asyncPipelines, forKey: "asyncPipelines") } }
    /// The folder that holds data/ and logs/; ~/cs2-metal unless moved.
    var home: URL { didSet { defaults.set(home.path, forKey: "home") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            "online": true, "overlay": true, "autoUpdateApp": true, "asyncPipelines": true,
        ])
        language = AppLanguage(rawValue: defaults.string(forKey: "language") ?? "") ?? .system
        online = defaults.bool(forKey: "online")
        acceptedOnlineRisk = defaults.bool(forKey: "acceptedOnlineRisk")
        launchOptions = defaults.string(forKey: "launchOptions") ?? ""
        overlay = defaults.bool(forKey: "overlay")
        autoUpdateApp = defaults.bool(forKey: "autoUpdateApp")
        prereleases = defaults.bool(forKey: "prereleases")
        asyncPipelines = defaults.bool(forKey: "asyncPipelines")
        home = defaults.string(forKey: "home").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Layout.defaultHome()
    }
}
