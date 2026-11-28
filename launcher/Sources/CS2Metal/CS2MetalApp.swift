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
                .frame(width: 960, height: 620)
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
        let deadline = Date().addingTimeInterval(1800)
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
