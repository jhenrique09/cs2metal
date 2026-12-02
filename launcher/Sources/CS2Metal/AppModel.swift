import AppKit
import CS2MetalKit
import Foundation
import Observation

/// Something the app is doing before the game starts, shown in place of the
/// Play button.
struct Activity: Equatable {
    enum Action: Equatable { case cancel, skipSteamWait, skipShaders }
    var title: String
    var detail: String?
    var fraction: Double?
    var action: Action?
}

/// A message across the top of the window.
struct Notice: Identifiable, Equatable {
    enum Kind { case info, success, error }
    let id = UUID()
    var kind: Kind
    var title: String
    var message: String?
    var log: URL?
}

enum AppUpdateState: Equatable {
    case idle, checking, upToDate
    case available(Release)
    case installing(Double?)
    case failed(String)
}

struct Session {
    let app: NSRunningApplication
    let plan: LaunchPlan
    let started: Date
}

/// What this Mac has of what the game needs, as the setup shows it.
struct Requirements: Equatable {
    var appleSilicon = SystemCheck.isAppleSilicon
    var system = SystemCheck.systemIsSupported
    var free: Int64?
    var needed: Int64 = 0
    var steam: SteamClient.Status = .notInstalled
    var steamRunning = false

    var spaceOK: Bool { needed == 0 || (free ?? 0) >= needed }

    var met: Bool { appleSilicon && system && spaceOK && steam == .ready }
}

enum InstallStepID: Int, CaseIterable, Identifiable {
    case steamcmd, game, runtime, prepare
    var id: Int { rawValue }
}

struct InstallStep: Equatable {
    enum State: Equatable { case pending, working, paused, done, failed(String) }
    var state: State = .pending
    var detail: String?
    var fraction: Double?
}

/// Speed and time left of a download, from the bytes seen over the last
/// twenty seconds.
struct RateMeter {
    private var samples: [(Date, Int64)] = []

    mutating func add(_ bytes: Int64, at now: Date = Date()) {
        if let last = samples.last, bytes < last.1 { samples.removeAll() }
        samples.append((now, bytes))
        samples.removeAll { now.timeIntervalSince($0.0) > 20 }
    }

    var rate: Double? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let seconds = last.0.timeIntervalSince(first.0)
        guard seconds >= 2 else { return nil }
        return Double(last.1 - first.1) / seconds
    }

    mutating func reset() { samples.removeAll() }
}

@MainActor @Observable
final class AppModel {
    enum Screen: Equatable { case placement, setup, home }
    enum SetupStep: Int, CaseIterable { case welcome, requirements, install, ready }

    let prefs: Preferences
    let bundle: BundledFiles
    let steamPaths: SteamPaths
    let arguments: [String]

    var screen: Screen = .setup
    var setupStep: SetupStep = .welcome
    var requirements = Requirements()
    var steps: [InstallStepID: InstallStep] = Dictionary(uniqueKeysWithValues: InstallStepID.allCases.map { ($0, InstallStep()) })
    var installation: Installation
    var activity: Activity?
    var session: Session?
    var notice: Notice?
    var appUpdate: AppUpdateState = .idle
    var showSettings = false
    var showOnlineRisk = false
    var steamInstall: Double?? = nil
    var shortcutBusy = false
    /// How Steam stands, kept current while the app runs (watchSteam).
    var steamStatus: SteamClient.Status = .notInstalled
    var steamRunning = false
    var shortcutAdded = false
    var addToSteamAtFinish = true
    /// Built for the snapshots of tools/package-app.sh: nothing starts by itself.
    var isSnapshot = false

    private var started = false
    private var playTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var skipSteamWait = false
    private var shaderTask: Task<ShaderPreparation, Error>?
    private var skippedShaders = false
    private var meter = RateMeter()
    private var lastUpdateCheck: (Date, Release?)?
    private var terminationObserver: NSObjectProtocol?

    init(prefs: Preferences? = nil, bundle: BundledFiles = .current(), steamPaths: SteamPaths = SteamPaths(),
         arguments: [String] = CommandLine.arguments) {
        let prefs = prefs ?? Preferences()
        self.prefs = prefs
        self.bundle = bundle
        self.steamPaths = steamPaths
        self.arguments = arguments
        Localizer.shared.configure(resources: bundle.resources, language: prefs.language)
        installation = Installation(layout: Layout(home: prefs.home))
    }

    var layout: Layout { Layout(home: prefs.home) }
    var steam: SteamClient { SteamClient(paths: steamPaths) }
    var steamcmd: SteamCMD {
        SteamCMD(directory: layout.steamcmd, contentLog: steamPaths.contentLog, manifests: depotManifests)
    }
    var depotManifests: DepotManifests { DepotManifests(depotCache: steamPaths.depotCache, store: layout.depotManifests) }
    var host: HostTools { HostTools(bundle: bundle, layout: layout, steam: steamPaths) }
    var playsOnline: Bool { prefs.online }
    var isBusy: Bool { activity != nil || session != nil }

    // MARK: - Start

    func start() {
        guard !started, !isSnapshot else { return }
        started = true
        listenForPlayRequests()
        watchSteam()
        if SystemCheck.placement() != .installed, !arguments.contains("--anywhere") {
            screen = .placement
            return
        }
        refreshInstallation()
        if arguments.contains("--after-update") {
            notice = Notice(kind: .success, title: L("update.done", AppVersion.current))
        }
        if installation.isReady {
            screen = .home
            // Only Steam's "Counter-Strike 2" starts the game by itself: its
            // shortcut runs the app with --play (shortcutProgram). Opened any
            // other way, the app waits for Play.
            if startedToPlay { play() }
        } else {
            screen = .setup
            setupStep = installation.game || installation.steamcmd ? .requirements : .welcome
        }
        Task { _ = await checkAppUpdate(force: false) }
    }

    func refreshInstallation() {
        installation = Installation(layout: layout)
        // A game installed before the app kept manifests gets its copy now,
        // while Steam's depotcache still holds them.
        if installation.game { depotManifests.keep(appManifest: layout.appManifest) }
    }

    func setLanguage(_ language: AppLanguage) {
        prefs.language = language
        Localizer.shared.setLanguage(language)
    }

    // MARK: - Setup

    func goTo(_ step: SetupStep) {
        setupStep = step
        if step == .requirements { watchRequirements() } else { refreshTask?.cancel() }
    }

    /// Reads the requirements again every two seconds while they show, so that
    /// installing Steam or freeing space is seen without a click.
    func watchRequirements() {
        guard !isSnapshot else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshRequirements()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refreshRequirements() async {
        let layout = self.layout
        let steam = self.steam
        let gamePresent = installation.game
        let value = await Task.detached { () -> Requirements in
            var r = Requirements()
            r.free = SystemCheck.freeSpace(at: layout.home)
            r.needed = gamePresent ? 0 : SteamApp.freeBytesForDownload
            r.steam = steam.status
            r.steamRunning = steam.isRunning
            return r
        }.value
        requirements = value
    }

    func installSteam() {
        steamInstall = .some(nil)
        Task {
            do {
                _ = try await steam.install { received, expected in
                    Task { @MainActor in
                        if let expected { self.steamInstall = .some(Double(received) / Double(expected)) }
                    }
                }
            } catch {
                show(error, title: L("requirements.steam.failed"))
            }
            steamInstall = nil
            await refreshRequirements()
        }
    }

    func openSteam() {
        steam.open()
    }

    /// Lets the person put the game's data somewhere else, such as an external
    /// disk: a `cs2-metal` folder inside the folder chosen, unless the chosen
    /// folder already is one.
    func chooseLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("requirements.location.choose")
        panel.message = L("requirements.location.message")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let isHome = FileManager.default.fileExists(atPath: url.appendingPathComponent("data").path)
            || url.lastPathComponent == "cs2-metal"
        prefs.home = isHome ? url : url.appendingPathComponent("cs2-metal", isDirectory: true)
        refreshInstallation()
        Task { await refreshRequirements() }
    }

    func beginInstall() {
        goTo(.install)
        installTask?.cancel()
        installTask = Task { await runInstall() }
    }

    func pauseInstall() {
        installTask?.cancel()
    }

    private var currentStep: InstallStepID? {
        InstallStepID.allCases.first { steps[$0]?.state == .working }
    }

    private func set(_ id: InstallStepID, _ state: InstallStep.State, detail: String? = nil, fraction: Double? = nil) {
        steps[id] = InstallStep(state: state, detail: detail, fraction: fraction)
    }

    private func runInstall() async {
        let layout = self.layout
        do {
            try FileManager.default.createDirectory(at: layout.data, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: layout.logs, withIntermediateDirectories: true)

            if !steamcmd.isInstalled {
                set(.steamcmd, .working, detail: L("install.steamcmd.downloading"))
                try await steamcmd.install { received, expected in
                    Task { @MainActor in
                        self.set(.steamcmd, .working, detail: L("install.steamcmd.downloading"),
                                 fraction: expected.map { Double(received) / Double($0) })
                    }
                }
            }
            set(.steamcmd, .done)
            try Task.checkCancellation()

            let existing = Installation(layout: layout)
            if !(existing.game && existing.baseline) {
                set(.game, .working, detail: L("install.game.starting"))
                meter.reset()
                try await steamcmd.installGame(into: layout.game) { event in
                    Task { @MainActor in self.apply(event, to: .game) }
                }
            }
            set(.game, .done, detail: GameBuild.installed(manifest: layout.appManifest).map { L("install.game.build", $0) })
            try Task.checkCancellation()

            let runtime = SteamRuntime(layout: layout)
            if !runtime.isInstalled {
                set(.runtime, .working, detail: L("install.runtime.downloading"))
                try await runtime.install { received, expected in
                    Task { @MainActor in
                        let detail = expected.map { L("install.bytesOf", ByteFormat.string(received), ByteFormat.string($0)) }
                        self.set(.runtime, .working, detail: detail, fraction: expected.map { Double(received) / Double($0) })
                    }
                }
            }
            set(.runtime, .done)
            try Task.checkCancellation()

            set(.prepare, .working, detail: L("install.prepare.shims"))
            try await host.makeShims()
            if !existing.baseline || !(existing.game && existing.baseline) {
                try await recordBaseline(step: .prepare)
            }
            set(.prepare, .done)
            refreshInstallation()
            shortcutAdded = SteamShortcuts.isListed(userdata: steamPaths.userdata, exe: AppModel.shortcutProgram)
            goTo(.ready)
        } catch is CancellationError {
            if let step = currentStep { steps[step]?.state = .paused }
        } catch let error as URLError where error.code == .cancelled {
            if let step = currentStep { steps[step]?.state = .paused }
        } catch {
            if let step = currentStep { set(step, .failed(error.localizedDescription)) }
        }
    }

    private func recordBaseline(step: InstallStepID?) async throws {
        let total = Double(SteamApp.installedBytes) / 1e9
        if let step { set(step, .working, detail: L("install.prepare.baseline"), fraction: 0) }
        try await host.recordBaseline { gb in
            Task { @MainActor in
                if let step { self.set(step, .working, detail: L("install.prepare.baseline"), fraction: min(gb / total, 1)) }
                else { self.activity?.fraction = min(gb / total, 1) }
            }
        }
    }

    /// Turns steamcmd's report into a step's line: what it does, how much, how
    /// fast, and how long is left.
    private func apply(_ event: SteamCMDEvent, to step: InstallStepID?) {
        var detail: String?
        var fraction: Double?
        switch event {
        case let .updatingItself(share):
            detail = L("install.steamcmd.updating")
            fraction = share
        case let .state(state, share, done, total):
            switch state.kind {
            case .downloading:
                meter.add(done)
                var parts = [L("install.bytesOf", ByteFormat.string(done), ByteFormat.string(total))]
                if let rate = meter.rate, rate > 0 {
                    parts.append(ByteFormat.rate(rate))
                    parts.append(L("install.timeLeft", ByteFormat.duration(Double(total - done) / rate)))
                }
                detail = parts.joined(separator: "  ·  ")
            case .verifying: detail = L("install.game.verifying", Int(share * 100))
            case .preparing: detail = L("install.game.preparing")
            case .committing: detail = L("install.game.committing")
            case .other: detail = state.name.capitalized
            }
            fraction = share
        case .success, .failure:
            return
        }
        if let step {
            set(step, .working, detail: detail, fraction: fraction)
        } else {
            activity?.detail = detail
            activity?.fraction = fraction
        }
    }

    func finishSetup(play: Bool) {
        let addShortcut = addToSteamAtFinish && !shortcutAdded
        screen = .home
        Task {
            if addShortcut { await addToSteam() }
            if play { self.play() }
        }
    }

    // MARK: - Steam library

    /// Adds the app to Steam's library as a non-Steam game. Steam reads its
    /// list only when it starts and writes it when it quits, so Steam is quit
    /// first and opened again after.
    func addToSteam() async {
        shortcutBusy = true
        defer { shortcutBusy = false }
        // A bootstrapper on its own counts: Steam is starting, or installing an
        // update, and would read the list before this writes it.
        let wasRunning = !SteamClient.processes().closed
        if wasRunning {
            activity = Activity(title: L("shortcut.quittingSteam"))
            switch await steam.quit() {
            case .closed:
                break
            case .stillRunning:
                activity = nil
                notice = Notice(kind: .error, title: L("shortcut.failed"), message: L("shortcut.steamWouldNotQuit"))
                return
            case .updating:
                activity = nil
                notice = Notice(kind: .error, title: L("shortcut.failed"), message: L("shortcut.steamUpdating"))
                return
            }
        }
        activity = Activity(title: L("shortcut.adding"))
        do {
            let icon = await makeShortcutIcon()
            // Earlier versions named the app's bundle, which starts it without
            // --play: that entry becomes this one.
            let changed = try SteamShortcuts.addToAccounts(userdata: steamPaths.userdata, name: "Counter-Strike 2",
                                                            exe: AppModel.shortcutProgram, icon: icon?.path ?? "",
                                                            launchOptions: AppModel.shortcutOptions,
                                                            replacing: [Bundle.main.bundleURL.path])
            shortcutAdded = true
            notice = Notice(kind: .success, title: L("shortcut.added"),
                            message: changed.isEmpty ? L("shortcut.alreadyThere") : L("shortcut.addedDetail"))
        } catch {
            show(error, title: L("shortcut.failed"))
        }
        if wasRunning {
            // quit() returned once neither of Steam's programs ran, so opening
            // it now starts it afresh.
            steam.open()
        }
        activity = nil
    }

    /// The shortcut's icon: the game's icon the app carries, copied beside the
    /// app's other files as a PNG, which Steam shows (it shows no .icns).
    private func makeShortcutIcon() async -> URL? {
        let out = layout.launcherFiles.appendingPathComponent("counter-strike-2.png")
        let source = bundle.resources.appendingPathComponent("game-icon.png")
        do {
            try FileManager.default.createDirectory(at: layout.launcherFiles, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: out.path) { try FileManager.default.removeItem(at: out) }
            try FileManager.default.copyItem(at: source, to: out)
            return out
        } catch {
            return nil
        }
    }

    // MARK: - Playing

    /// Started by the Steam shortcut, or again after an update asked from one.
    var startedToPlay: Bool { arguments.contains("--play") }

    /// What the Steam shortcut runs: the app's program itself, with --play, so
    /// that the argument reaches the app however Steam opens programs.
    static var shortcutProgram: String { Bundle.main.executableURL?.path ?? Bundle.main.bundleURL.path }
    static let shortcutOptions = "--play"

    /// Steam runs the program directly, so with the app already open it would
    /// start a second copy; that copy asks this one to play and quits.
    static let playRequest = Notification.Name("local.cs2metal.launcher.play")

    /// Reads Steam's state when an application opens or quits, and every five
    /// seconds besides (signing in changes no process), so that the home
    /// screen says what Steam is doing now.
    func watchSteam() {
        refreshSteam()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { self.refreshSteam() }
            }
        }
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                refreshSteam()
            }
        }
    }

    func refreshSteam() {
        let steam = self.steam
        Task.detached(priority: .utility) {
            let status = steam.status
            let running = steam.isRunning
            await MainActor.run {
                if self.steamStatus != status { self.steamStatus = status }
                if self.steamRunning != running { self.steamRunning = running }
            }
        }
    }

    func listenForPlayRequests() {
        DistributedNotificationCenter.default().addObserver(forName: AppModel.playRequest, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                if self.screen == .home { self.play() }
            }
        }
    }

    func play() {
        guard !isBusy else { return }
        if playsOnline, !prefs.acceptedOnlineRisk {
            showOnlineRisk = true
            return
        }
        notice = nil
        playTask = Task { await runPlay() }
    }

    func acceptOnlineRisk(online: Bool) {
        showOnlineRisk = false
        prefs.online = online
        if online { prefs.acceptedOnlineRisk = true }
        play()
    }

    func cancelActivity() {
        playTask?.cancel()
        activity = nil
    }

    func skipWaitingForSteam() {
        skipSteamWait = true
    }

    func skipShaders() {
        skippedShaders = true
        shaderTask?.cancel()
    }

    /// Before a start, Metal's shader cache is prepared from the record of
    /// the game's pipelines: a moment when it holds them, a replay with its
    /// progress after a change of driver or macOS, so that a first match does
    /// not stop to compile them (docs/SHADER_CACHE_DECISION.md). It can be
    /// skipped; a failure is said and does not keep the game from starting.
    private func prepareShaders() async {
        skippedShaders = false
        activity = Activity(title: L("activity.shaders"), action: .skipShaders)
        let host = self.host
        let task = Task<ShaderPreparation, Error> {
            try await host.prepareShaders { done, total in
                Task { @MainActor in
                    guard self.activity?.action == .skipShaders else { return }
                    self.activity = Activity(title: L("activity.shaders"), detail: L("activity.shaders.detail", done, total),
                                             fraction: total > 0 ? Double(done) / Double(total) : nil, action: .skipShaders)
                }
            }
        }
        shaderTask = task
        defer { shaderTask = nil }
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        switch result {
        case .success, .failure(is CancellationError):
            if skippedShaders { notice = Notice(kind: .info, title: L("shaders.skipped")) }
        case let .failure(error):
            notice = Notice(kind: .error, title: L("shaders.failed"), message: error.localizedDescription)
        }
    }

    /// The maps the tour visits and about how long it takes, in minutes.
    var mapTour: (maps: [String], minutes: Int) {
        let maps = MapTour.maps(in: layout)
        return (maps, MapTour.minutes(maps.count))
    }

    /// A first record of the game's pipelines: the game started offline once
    /// and taken to each map, with bots, through its remote console, then
    /// quit (MapTour, docs/SHADER_CACHE_DECISION.md). Cancel ends it.
    func recordMaps() {
        guard !isBusy, installation.isReady, bundle.hasShaderCache, !mapTour.maps.isEmpty else { return }
        notice = nil
        playTask = Task { await runMapTour() }
    }

    private func runMapTour() async {
        var game: NSRunningApplication?
        defer {
            activity = nil
            refreshInstallation()
        }
        let maps = mapTour.maps
        do {
            if let running = GameLauncher.runningGame(hostApp: bundle.hostApp) {
                running.activate()
                notice = Notice(kind: .info, title: L("play.alreadyRunning"))
                return
            }
            try await ensureSteam()
            activity = Activity(title: L("activity.preparing"), action: .cancel)
            try await host.makeShims()
            await GameLauncher.applyFirstLaunchPreset(bundle: bundle, layout: layout, steam: steamPaths)
            GameLauncher.keepConsoleLog(layout: layout)
            try Task.checkCancellation()
            await prepareShaders()
            try Task.checkCancellation()

            // The log the last session left is kept; an empty one keeps its
            // "in game" from being taken for this one's.
            try? Data().write(to: layout.consoleLog)
            let console = ConsoleLog(url: layout.consoleLog)
            let plan = GameLauncher.plan(bundle: bundle, layout: layout, steam: steamPaths, options: LaunchOptions(
                online: false, extraArguments: MapTour.arguments(first: maps[0]), overlay: false, asyncPipelines: false,
                background: true))
            game = try await GameLauncher.start(plan)
            var visited = 0
            for (index, map) in maps.enumerated() {
                let step = { (detail: String) in
                    Activity(title: L("tour.title"), detail: detail,
                             fraction: Double(index) / Double(maps.count), action: .cancel)
                }
                activity = step(L("tour.loading", map, index + 1, maps.count))
                var mark: UInt64 = 0
                if index > 0 {
                    mark = console.end()
                    EngineConsole.send("map \(map)")
                }
                let started = Date()
                var arrived = false
                while Date().timeIntervalSince(started) < MapTour.loadTimeout {
                    guard let game, !game.isTerminated else { throw SetupError.host(L("tour.gameEnded")) }
                    if console.contains(ConsoleLog.inGame, after: mark) {
                        arrived = true
                        break
                    }
                    try await Task.sleep(for: .seconds(1))
                }
                guard arrived else { continue }
                activity = step(L("tour.visiting", map, index + 1, maps.count))
                try await Task.sleep(for: .seconds(3))
                // In a team the player's own view is drawn too; then the
                // weapons and grenades, and what they draw.
                for (command, wait) in MapTour.actions {
                    EngineConsole.send(command)
                    try await Task.sleep(for: .seconds(wait))
                }
                try await Task.sleep(for: .seconds(MapTour.stay))
                visited += 1
            }
            activity = Activity(title: L("tour.title"), detail: L("tour.quitting"), fraction: 1)
            await endTour(game)
            notice = Notice(kind: .success, title: L("tour.done", visited))
        } catch is CancellationError {
            await endTour(game)
        } catch {
            await endTour(game)
            show(error, title: L("tour.failed"))
        }
    }

    /// Quits the tour's game through its console, as its menu would; asks
    /// macOS to quit it if it has not after a minute.
    private func endTour(_ game: NSRunningApplication?) async {
        guard let game, !game.isTerminated else { return }
        EngineConsole.send("quit")
        let deadline = Date().addingTimeInterval(60)
        while !game.isTerminated, Date() < deadline {
            try? await Task.sleep(for: .seconds(1))
        }
        if !game.isTerminated { game.terminate() }
    }

    private func runPlay() async {
        defer { if session == nil { activity = nil } }
        do {
            if let running = GameLauncher.runningGame(hostApp: bundle.hostApp) {
                running.activate()
                notice = Notice(kind: .info, title: L("play.alreadyRunning"))
                return
            }
            // The app first: an update that fails to install never keeps the game from starting.
            if prefs.autoUpdateApp {
                activity = Activity(title: L("activity.checkingApp"), action: .cancel)
                if let release = await checkAppUpdate(force: false), SelfUpdater().canReplace {
                    if await installAppUpdate(release, thenPlay: true) { return }
                }
            }
            try Task.checkCancellation()

            activity = Activity(title: L("activity.checkingGame"), action: .cancel)
            refreshInstallation()
            // CS2METAL_NO_UPDATE=1, as run.sh honours it: no question to Steam.
            let askSteam = ProcessInfo.processInfo.environment["CS2METAL_NO_UPDATE"] != "1"
            if askSteam, let offered = try? await steamcmd.offeredBuild(), offered != installation.build {
                try await updateGame(to: offered)
            }
            try Task.checkCancellation()

            try await ensureSteam()
            try Task.checkCancellation()

            activity = Activity(title: L("activity.preparing"))
            try await host.makeShims()
            await GameLauncher.applyFirstLaunchPreset(bundle: bundle, layout: layout, steam: steamPaths)
            GameLauncher.keepConsoleLog(layout: layout)
            try Task.checkCancellation()

            await prepareShaders()
            try Task.checkCancellation()

            activity = Activity(title: L("activity.starting"))
            let plan = GameLauncher.plan(bundle: bundle, layout: layout, steam: steamPaths, options: LaunchOptions(
                online: playsOnline, extraArguments: prefs.launchOptions, overlay: prefs.overlay,
                asyncPipelines: prefs.asyncPipelines))
            guard bundle.hasHost else { throw SetupError.hostMissing }
            let app = try await GameLauncher.start(plan)
            session = Session(app: app, plan: plan, started: Date())
            activity = nil
            watch(app)
            leaveDock()
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            show(error, title: L("play.failed"))
        }
    }

    /// Brings the game up to date with steamcmd, then hashes it again into
    /// the baseline the host verifies.
    private func updateGame(to offered: String) async throws {
        let from = installation.build ?? "?"
        activity = Activity(title: L("activity.updatingGame"), detail: L("activity.updatingGame.detail", from, offered),
                            fraction: 0, action: .cancel)
        meter.reset()
        try await steamcmd.installGame(into: layout.game) { event in
            Task { @MainActor in self.apply(event, to: nil) }
        }
        activity = Activity(title: L("activity.recordingBaseline"), fraction: 0)
        try await recordBaseline(step: nil)
        refreshInstallation()
    }

    /// Steam must run. If it is not running it is opened, and the app waits
    /// for its sign-in, at most a minute, or until the person says to go on.
    private func ensureSteam() async throws {
        guard steam.status != .notInstalled, steam.status != .notSetUp else { throw SetupError.steamNotInstalled }
        // A Steam that already runs is taken as it is, as run.sh does: it may
        // be in offline mode on purpose.
        guard !steam.isRunning else { return }
        activity = Activity(title: L("activity.openingSteam"), action: .cancel)
        steam.open()
        let deadline = Date().addingTimeInterval(120)
        while !steam.isRunning {
            guard Date() < deadline else { throw SetupError.steamNotInstalled }
            try await Task.sleep(for: .seconds(1))
        }
        guard steam.connection != .signedIn else { return }
        skipSteamWait = false
        activity = Activity(title: L("activity.waitingSteam"), detail: L("activity.waitingSteam.detail"),
                            action: .skipSteamWait)
        let signInDeadline = Date().addingTimeInterval(60)
        while steam.connection != .signedIn, !skipSteamWait, Date() < signInDeadline {
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func watch(_ app: NSRunningApplication) {
        if let terminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver) }
        let pid = app.processIdentifier
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let ended = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  ended.processIdentifier == pid else { return }
            MainActor.assumeIsolated { self?.sessionEnded() }
        }
        if app.isTerminated { sessionEnded() }
    }

    private func sessionEnded() {
        guard let session else { return }
        self.session = nil
        if let terminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver) }
        terminationObserver = nil
        let seconds = Date().timeIntervalSince(session.started)
        returnToDock()
        // Started from Steam, the app ends with the game, so that Steam sees
        // the game stop; a game that stopped early is reported first.
        if startedToPlay, seconds >= 45 {
            NSApp.terminate(nil)
            return
        }
        if seconds < 45 {
            notice = Notice(kind: .error, title: L("session.stoppedEarly"),
                            message: L("session.stoppedEarly.detail", ByteFormat.duration(seconds)), log: session.plan.log)
        } else {
            // A session that ended well needs no log; one that stopped early
            // offers it, above.
            notice = Notice(kind: .info, title: L("session.ended", ByteFormat.duration(seconds)))
        }
    }

    /// While the game runs the app leaves the Dock and the app switcher: the
    /// game is an application of its own, with the same icon, and two equal
    /// icons side by side read as one app open twice. Opened again meanwhile
    /// (Finder, Spotlight, Launchpad), it comes back, through `returnToDock`.
    private func leaveDock() {
        NSApp.hide(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    /// Back in the Dock, in front, with its window.
    func returnToDock() {
        NSApp.setActivationPolicy(.regular)
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.isVisible || $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }

    func stopGame(force: Bool = false) {
        guard let session else { return }
        if force { session.app.forceTerminate() } else { session.app.terminate() }
    }

    func showGame() {
        session?.app.activate()
    }

    // MARK: - Maintenance

    /// Downloads the runtime's libraries again if any is missing, checks every
    /// game file with steamcmd, downloads what differs, and records the
    /// baseline again.
    func repairGame() {
        guard !isBusy else { return }
        showSettings = false
        playTask = Task {
            defer { activity = nil }
            do {
                let runtime = SteamRuntime(layout: layout)
                if !runtime.isInstalled {
                    activity = Activity(title: L("repair.runtime"), fraction: 0, action: .cancel)
                    try await runtime.install { received, expected in
                        Task { @MainActor in
                            self.activity?.fraction = expected.map { Double(received) / Double($0) }
                        }
                    }
                }
                activity = Activity(title: L("activity.repairing"), fraction: 0, action: .cancel)
                meter.reset()
                try await steamcmd.installGame(into: layout.game) { event in
                    Task { @MainActor in self.apply(event, to: nil) }
                }
                activity = Activity(title: L("activity.recordingBaseline"), fraction: 0)
                try await recordBaseline(step: nil)
                refreshInstallation()
                notice = Notice(kind: .success, title: L("repair.done"))
            } catch is CancellationError {
            } catch {
                show(error, title: L("repair.failed"))
            }
        }
    }

    func openLogs() {
        try? FileManager.default.createDirectory(at: layout.logs, withIntermediateDirectories: true)
        NSWorkspace.shared.open(layout.logs)
    }

    func openDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([layout.home])
    }

    func open(_ log: URL) {
        NSWorkspace.shared.open(log)
    }

    // MARK: - Updates of the app

    /// The newest release, if newer than this app; asked at most every ten
    /// minutes unless forced.
    @discardableResult
    func checkAppUpdate(force: Bool) async -> Release? {
        guard let repository = AppVersion.repository else { return nil }
        if !force, let (when, release) = lastUpdateCheck, Date().timeIntervalSince(when) < 600 { return release }
        if force { appUpdate = .checking }
        do {
            let release = try await ReleaseChecker(repository: repository)
                .update(from: AppVersion.current, includePrereleases: prefs.prereleases)
            lastUpdateCheck = (Date(), release)
            if let release {
                if case .installing = appUpdate {} else { appUpdate = .available(release) }
            } else {
                appUpdate = .upToDate
            }
            return release
        } catch {
            if force { appUpdate = .failed(error.localizedDescription) } else if appUpdate == .checking { appUpdate = .idle }
            return nil
        }
    }

    /// Installs a release and starts it; false if that failed, and this app goes on.
    @discardableResult
    func installAppUpdate(_ release: Release, thenPlay: Bool) async -> Bool {
        appUpdate = .installing(nil)
        activity = Activity(title: L("activity.updatingApp", release.version?.description ?? release.tagName), fraction: 0)
        do {
            let app = try await SelfUpdater().install(release) { received, expected in
                Task { @MainActor in
                    let share = expected.map { Double(received) / Double($0) }
                    self.appUpdate = .installing(share)
                    self.activity?.fraction = share
                }
            }
            SelfUpdater.relaunch(app, arguments: ["--after-update", thenPlay ? "--play" : "--no-play"])
            return true
        } catch {
            appUpdate = .failed(error.localizedDescription)
            notice = Notice(kind: .error, title: L("update.failed"), message: error.localizedDescription)
            activity = nil
            return false
        }
    }

    func updateAppNow() {
        guard case let .available(release) = appUpdate, !isBusy else { return }
        Task { await installAppUpdate(release, thenPlay: false) }
    }

    func openReleasePage() {
        if case let .available(release) = appUpdate { NSWorkspace.shared.open(release.htmlURL) }
    }

    // MARK: - Moving into Applications

    func moveToApplications() {
        Task {
            do {
                let app = try await SystemCheck.moveToApplications()
                SelfUpdater.relaunch(app)
            } catch {
                show(error, title: L("placement.failed"))
            }
        }
    }

    private func show(_ error: Error, title: String) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        notice = Notice(kind: .error, title: title, message: message, log: session?.plan.log)
    }
}
