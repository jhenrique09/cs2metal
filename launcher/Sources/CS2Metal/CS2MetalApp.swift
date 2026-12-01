import AppKit
import CS2MetalKit
import SwiftUI

@main
struct CS2MetalApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("CS2 Metal", id: "main") {
            RootView()
                .environment(delegate.model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(L("settings.title") + "…") { delegate.model.showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {
                Button(L("home.help")) {
                    if let repository = AppVersion.repository, let url = URL(string: "https://github.com/\(repository)#readme") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model = AppModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        // `--snapshot <dir>` renders every screen to PNG files and quits: the
        // check that the windows lay out in both languages, without the screen.
        let args = CommandLine.arguments
        // An option this build does not know ends it, rather than opening the
        // window and starting the game as if nothing had been asked.
        let known: Set<String> = ["--snapshot", "--headless", "--headless-setup", "--diagnose", "--play", "--no-play",
                                  "--after-update", "--anywhere"]
        if let unknown = args.dropFirst().first(where: { $0.hasPrefix("--") && !known.contains($0) }) {
            FileHandle.standardError.write(Data("CS2Metal: unknown option \(unknown)\n".utf8))
            exit(64)
        }
        // Started by the Steam shortcut while the app is already open (Steam
        // runs the program itself, not through LaunchServices): the open one
        // plays, and this one ends.
        if args.contains("--play"), let bundleID = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
               .first(where: { $0.processIdentifier != getpid() }) {
            DistributedNotificationCenter.default().postNotificationName(AppModel.playRequest, object: nil,
                                                                         userInfo: nil, deliverImmediately: true)
            other.activate()
            exit(0)
        }
        if let at = args.firstIndex(of: "--snapshot"), at + 1 < args.count {
            MainActor.assumeIsolated {
                Snapshots.render(to: URL(fileURLWithPath: args[at + 1], isDirectory: true))
            }
            exit(0)
        }
        // `--headless-setup` runs the setup's download and preparation steps
        // without a window, printing each step's state, and quits with status 0
        // once the game is ready: the end-to-end test of the setup, run against
        // CS2METAL_HOME (tools/test-app-setup.sh gives it a fake steamcmd).
        if args.contains("--headless-setup") {
            MainActor.assumeIsolated { HeadlessSetup.run() }
        }
        // `--headless <action>` runs what one button does, without a window,
        // for the tests in tools/ and docs/STANDALONE_APP.md: move-to-applications,
        // install-steam, add-to-steam, update.
        if let at = args.firstIndex(of: "--headless"), at + 1 < args.count {
            MainActor.assumeIsolated { HeadlessAction.run(args[at + 1]) }
        }
        // `--diagnose` prints what the app sees on this Mac, for bug reports.
        if args.contains("--diagnose") {
            let bundle = BundledFiles.current()
            Localizer.shared.configure(resources: bundle.resources, language: .english)
            let home = UserDefaults.standard.string(forKey: "home").map { URL(fileURLWithPath: $0) } ?? Layout.defaultHome()
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                print(await Diagnostics.report(bundle: bundle, layout: Layout(home: home), steam: SteamPaths(),
                                               repository: AppVersion.repository))
                done.signal()
            }
            done.wait()
            exit(0)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // While the game runs the window may be closed; the app stays to see it end.
        MainActor.assumeIsolated { model.session == nil }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Opened again while the game runs, when the app is out of the Dock.
        if sender.activationPolicy() != .regular {
            MainActor.assumeIsolated { model.returnToDock() }
            return false
        }
        if !hasVisibleWindows { sender.windows.first?.makeKeyAndOrderFront(nil) }
        return true
    }
}

@MainActor
enum HeadlessSetup {
    static func run() -> Never {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "cs2metal.headless") ?? .standard)
        prefs.home = Layout.defaultHome()
        let model = AppModel(prefs: prefs, arguments: ["CS2Metal", "--no-play"])
        model.isSnapshot = true
        Localizer.shared.setLanguage(.english)
        model.refreshInstallation()
        model.beginInstall()
        var last = ""
        let deadline = Date().addingTimeInterval(4 * 3600)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let line = InstallStepID.allCases.map { id -> String in
                let step = model.steps[id] ?? InstallStep()
                let state: String
                switch step.state {
                case .pending: state = "pending"
                case .working: state = "working"
                case .paused: state = "paused"
                case .done: state = "done"
                case let .failed(message): state = "failed: \(message)"
                }
                return "\(id): \(state)" + (step.detail.map { " (\($0))" } ?? "")
            }.joined(separator: " | ")
            if line != last {
                print("setup: \(line)")
                last = line
            }
            if model.setupStep == .ready {
                print("setup: ready, build \(model.installation.build ?? "?")")
                exit(0)
            }
            if model.steps.values.contains(where: { if case .failed = $0.state { return true }; return false }) {
                exit(1)
            }
        }
        print("setup: timed out")
        exit(2)
    }
}

@MainActor
enum HeadlessAction {
    static func run(_ action: String) -> Never {
        let bundle = BundledFiles.current()
        Localizer.shared.configure(resources: bundle.resources, language: .english)
        var status: Int32 = 1
        var finished = false
        Task { @MainActor in
            defer { finished = true }
            do {
                switch action {
                case "move-to-applications":
                    print("placement: \(SystemCheck.placement())")
                    let app = try await SystemCheck.moveToApplications()
                    let quarantined = (try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xattr"),
                                                                     ["-p", "com.apple.quarantine", app.path]))?.status == 0
                    print("moved to \(app.path), quarantined: \(quarantined), placement there: \(SystemCheck.placement(of: app))")
                    status = 0
                case "install-steam":
                    print("before: \(SteamClient().status)")
                    let app = try await SteamClient().install { received, expected in
                        if let expected, received == expected { print("downloaded \(received) bytes") }
                    }
                    print("installed \(app.path); now: \(SteamClient().status)")
                    status = 0
                case "add-to-steam":
                    let model = AppModel(arguments: ["CS2Metal", "--no-play"])
                    model.isSnapshot = true
                    await model.addToSteam()
                    print("notice: \(model.notice?.title ?? "none") \(model.notice?.message ?? "")")
                    print("listed: \(SteamShortcuts.isListed(userdata: SteamPaths().userdata, exe: AppModel.shortcutProgram))")
                    status = model.shortcutAdded ? 0 : 1
                case "update":
                    guard let repository = AppVersion.repository else { print("no repository"); break }
                    print("current: \(AppVersion.current)")
                    guard let release = try await ReleaseChecker(repository: repository).update(from: AppVersion.current) else {
                        print("no update")
                        status = 0
                        break
                    }
                    print("update: \(release.tagName)")
                    let app = try await SelfUpdater().install(release)
                    // Read from the file: Bundle caches what it read at that path before.
                    let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
                    let installed = info?["CFBundleShortVersionString"] as? String
                    print("installed \(installed ?? "?") at \(app.path)")
                    status = installed == release.version?.description ? 0 : 1
                default:
                    print("unknown action \(action)")
                }
            } catch {
                print("failed: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
            }
        }
        while !finished {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        exit(status)
    }
}
