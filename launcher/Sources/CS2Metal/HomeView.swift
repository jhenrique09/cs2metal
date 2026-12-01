import CS2MetalKit
import SwiftUI

/// The launcher: the game, the Play button, what is happening on the way to
/// the game, and how things stand.
struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Header()
                .padding(.horizontal, 28)
                .padding(.top, 4)
                .padding(.bottom, 6)
            Form {
                if model.session != nil || model.activity != nil {
                    Section { ActivitySection() }
                }
                StatusSection()
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            Footer()
                .padding(.horizontal, 28)
                .padding(.bottom, 14)
        }
        .animation(.easeInOut(duration: 0.2), value: model.activity)
    }
}

/// The game's icon and name, and the Play button.
private struct Header: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 18) {
            GameIcon(size: 72)
            VStack(alignment: .leading, spacing: 3) {
                Text("Counter-Strike 2").font(.title.weight(.semibold))
                Text(subtitle).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button {
                model.play()
            } label: {
                Text(L("home.play"))
                    .frame(minWidth: 110)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            .disabled(model.session != nil || model.activity != nil)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let build = model.installation.build { parts.append(L("home.build", build)) }
        if !model.playsOnline { parts.append(L("home.offline")) }
        return parts.joined(separator: " · ")
    }
}

/// The game while it runs, or the steps before it starts.
private struct ActivitySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.session {
            LabeledContent {
                HStack {
                    Button(L("running.show")) { model.showGame() }
                    Menu {
                        Button(L("running.quit")) { model.stopGame() }
                        Button(L("running.forceQuit")) { model.stopGame(force: true) }
                        Divider()
                        Button(L("notice.showLog")) { model.open(session.plan.log) }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            } label: {
                Text(L("running.title"))
                TimelineView(.periodic(from: session.started, by: 1)) { context in
                    Text(L("running.detail", ByteFormat.duration(context.date.timeIntervalSince(session.started))))
                        .monospacedDigit()
                }
            }
        } else if let activity = model.activity {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(activity.title)
                    Spacer()
                    switch activity.action {
                    case .cancel: Button(L("common.cancel")) { model.cancelActivity() }
                    case .skipSteamWait: Button(L("activity.waitingSteam.skip")) { model.skipWaitingForSteam() }
                    case .skipShaders: Button(L("activity.shaders.skip")) { model.skipShaders() }
                    case nil: EmptyView()
                    }
                }
                if let fraction = activity.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                if let detail = activity.detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// What stands where: Steam, the app, the library entry.
private struct StatusSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            LabeledContent("Steam", value: steamText)
            LabeledContent(L("home.status.launcher")) {
                HStack(spacing: 10) {
                    Text(appText).foregroundStyle(updateAvailable ? Color.accentColor : .secondary)
                    if updateAvailable, !model.isBusy {
                        Button(L("update.notes")) { model.openReleasePage() }.buttonStyle(.link)
                        Button(L("update.install")) { model.updateAppNow() }
                    } else if model.appUpdate == .checking {
                        ProgressView().controlSize(.small)
                    } else if !installingUpdate {
                        Button(L("settings.checkNow")) { Task { await model.checkAppUpdate(force: true) } }
                    }
                }
            }
            if !model.pipelinesRecorded {
                LabeledContent(L("home.shaders")) {
                    HStack(spacing: 10) {
                        Text(L("home.shaders.none")).foregroundStyle(.secondary)
                        Button(L("home.shaders.record", model.mapTour.minutes)) { model.recordMaps() }
                            .disabled(model.isBusy)
                    }
                }
                .help(L("settings.shaders.detail", model.mapTour.minutes))
            }
            LabeledContent(L("home.library")) {
                if model.shortcutAdded {
                    Text(L("home.library.added")).foregroundStyle(.secondary)
                } else {
                    Button(L("home.library.add")) { Task { await model.addToSteam() } }
                        .disabled(model.isBusy || model.shortcutBusy)
                }
            }
        } footer: {
            if !model.playsOnline {
                Text(L("home.offlineNote")).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            guard !model.isSnapshot else { return }
            model.shortcutAdded = SteamShortcuts.isListed(userdata: model.steamPaths.userdata, exe: AppModel.shortcutProgram)
        }
    }

    private var installingUpdate: Bool {
        if case .installing = model.appUpdate { return true }
        return false
    }

    private var updateAvailable: Bool {
        if case .available = model.appUpdate { return true }
        return false
    }

    private var steamText: String {
        switch model.steamStatus {
        case .notInstalled, .notSetUp: return L("home.status.steamMissing")
        case .noAccount: return L("home.status.steamSignIn")
        case .ready: return model.steamRunning ? L("home.status.steamRunning") : L("home.status.steamOpens")
        }
    }

    private var appText: String {
        switch model.appUpdate {
        case .available(let release): return L("update.available", release.version?.description ?? release.tagName)
        case .installing: return L("update.installing")
        case .checking: return L("update.checking")
        case .failed: return L("home.status.version", AppVersion.current)
        case .idle, .upToDate: return L("home.status.upToDate", AppVersion.current)
        }
    }
}

private struct Footer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            Button(L("home.logs")) { model.openLogs() }
            Button(L("home.dataFolder")) { model.openDataFolder() }
            Button(L("home.help")) {
                if let repository = AppVersion.repository, let url = URL(string: "https://github.com/\(repository)#readme") {
                    NSWorkspace.shared.open(url)
                }
            }
            Spacer()
            Text(L("home.disclaimer")).foregroundStyle(.tertiary)
        }
        .buttonStyle(.link)
        .font(.callout)
    }
}
