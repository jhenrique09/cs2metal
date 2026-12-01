import AppKit
import CS2MetalKit
import SwiftUI

/// Renders each screen, in each language, in sample states, to PNG files:
/// `CS2Metal --snapshot <dir>`. The windows are drawn off screen; nothing is
/// read from the screen, and nothing the samples show is real.
@MainActor
enum Snapshots {
    static func render(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for language in [AppLanguage.english, .portuguese] {
            for (name, configure) in samples {
                // Each sample starts from the defaults, in a domain of its own.
                let suite = "cs2metal.snapshot.\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite) ?? .standard
                defer { defaults.removePersistentDomain(forName: suite) }
                let prefs = Preferences(defaults: defaults)
                prefs.language = language
                // A neutral path, unless CS2METAL_HOME names a tree to show
                // (one with the game's icon, say).
                prefs.home = ProcessInfo.processInfo.environment["CS2METAL_HOME"].map { _ in Layout.defaultHome() }
                    ?? URL(fileURLWithPath: "/Users/user/cs2-metal")
                let model = AppModel(prefs: prefs, arguments: ["CS2Metal"])
                Localizer.shared.setLanguage(language)
                model.isSnapshot = true
                configure(model)
                let view: AnyView
                switch name {
                case "settings": view = AnyView(SettingsView().environment(model))
                case "online-risk": view = AnyView(OnlineRiskView().environment(model))
                default: view = AnyView(RootView().environment(model))
                }
                write(view, to: directory.appendingPathComponent("\(language.rawValue)-\(name).png"))
            }
        }
    }

    private static func write(_ view: AnyView, to file: URL) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        hosting.layoutSubtreeIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
        print("snapshot: \(file.lastPathComponent) \(Int(hosting.bounds.width))x\(Int(hosting.bounds.height))")
    }

    private static func sampleRelease() -> Release? {
        let json = """
        {"tag_name": "v0.3.0", "name": "0.3.0", "body": "", "html_url": "https://github.com/example/cs2metal/releases/tag/v0.3.0",
         "prerelease": false, "draft": false,
         "assets": [{"name": "CS2Metal-0.3.0.zip", "browser_download_url": "https://example.invalid/a.zip", "size": 1},
                    {"name": "SHA256SUMS", "browser_download_url": "https://example.invalid/s", "size": 1}]}
        """
        return try? JSONDecoder().decode(Release.self, from: Data(json.utf8))
    }

    private static func ready(_ m: AppModel) {
        m.screen = .home
        m.installation.steamcmd = true
        m.installation.game = true
        m.installation.runtime = true
        m.installation.baseline = true
        m.installation.build = "26879581"
        m.steamStatus = .ready
        m.steamRunning = true
    }

    private static var samples: [(String, (AppModel) -> Void)] {
        [
            ("placement", { $0.screen = .placement }),
            ("setup-welcome", { $0.screen = .setup; $0.setupStep = .welcome }),
            ("setup-requirements", { m in
                m.screen = .setup; m.setupStep = .requirements
                m.requirements = Requirements(appleSilicon: true, system: true, free: 412_000_000_000,
                                              needed: SteamApp.freeBytesForDownload, steam: .notInstalled, steamRunning: false)
            }),
            ("setup-requirements-ready", { m in
                m.screen = .setup; m.setupStep = .requirements
                m.requirements = Requirements(appleSilicon: true, system: true, free: 52_000_000_000,
                                              needed: SteamApp.freeBytesForDownload, steam: .ready, steamRunning: true)
            }),
            ("setup-install", { m in
                m.screen = .setup; m.setupStep = .install
                m.steps[.steamcmd] = InstallStep(state: .done)
                m.steps[.game] = InstallStep(state: .working,
                                             detail: L("install.bytesOf", ByteFormat.string(23_400_000_000), ByteFormat.string(61_200_000_000))
                                                 + "  ·  " + ByteFormat.rate(48_000_000) + "  ·  "
                                                 + L("install.timeLeft", ByteFormat.duration(788)),
                                             fraction: 0.382)
            }),
            ("setup-install-failed", { m in
                m.screen = .setup; m.setupStep = .install
                m.steps[.steamcmd] = InstallStep(state: .done)
                m.steps[.game] = InstallStep(state: .failed(SetupError.steamcmd("Error! App '730' state is 0x202 after update job.")
                    .errorDescription ?? ""))
            }),
            ("setup-ready", { m in
                m.screen = .setup; m.setupStep = .ready
                m.installation.build = "26879581"
            }),
            ("home", { m in
                ready(m)
                if let release = sampleRelease() { m.appUpdate = .available(release) }
            }),
            ("home-updating", { m in
                ready(m)
                m.activity = Activity(title: L("activity.updatingGame"),
                                      detail: L("activity.updatingGame.detail", "26879581", "26901234"),
                                      fraction: 0.46, action: .cancel)
            }),
            ("home-steam", { m in
                ready(m)
                m.activity = Activity(title: L("activity.waitingSteam"), detail: L("activity.waitingSteam.detail"),
                                      action: .skipSteamWait)
            }),
            ("home-shaders", { m in
                ready(m)
                m.activity = Activity(title: L("activity.shaders"), detail: L("activity.shaders.detail", 412, 1873),
                                      fraction: 0.22, action: .skipShaders)
            }),
            ("home-tour", { m in
                ready(m)
                m.pipelinesRecorded = false
                m.activity = Activity(title: L("tour.title"), detail: L("tour.visiting", "de_inferno", 4, 11),
                                      fraction: 3.0 / 11, action: .cancel)
            }),
            ("home-running", { m in
                ready(m)
                let plan = LaunchPlan(hostApp: URL(fileURLWithPath: "/tmp/x.app"), arguments: [],
                                      environment: [:], log: URL(fileURLWithPath: "/tmp/x.log"), online: true)
                m.session = Session(app: NSRunningApplication.current, plan: plan, started: Date().addingTimeInterval(-1_520))
            }),
            ("home-error", { m in
                ready(m)
                m.prefs.online = false
                m.notice = Notice(kind: .error, title: L("session.stoppedEarly"),
                                  message: L("session.stoppedEarly.detail", ByteFormat.duration(12)),
                                  log: URL(fileURLWithPath: "/tmp/x.log"))
            }),
            ("settings", { m in ready(m); m.appUpdate = .upToDate }),
            ("online-risk", { ready($0) }),
        ]
    }
}
