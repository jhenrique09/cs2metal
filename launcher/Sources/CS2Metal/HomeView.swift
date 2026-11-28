import CS2MetalKit
import SwiftUI

/// The launcher: what is installed, the Play button, and what happens on the
/// way to the game.
struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                Text(L("home.kicker")).font(Theme.label).tracking(2.2).foregroundStyle(Theme.amber)
                Text("Counter-Strike 2").font(Theme.title(46)).foregroundStyle(Theme.text)
                    .padding(.top, 8)
                HStack(spacing: 8) {
                    if let build = model.installation.build {
                        Chip(text: L("home.build", build), systemImage: "shippingbox.fill")
                    }
                    if model.playsOnline {
                        Chip(text: L("home.online"), systemImage: "globe", tint: Theme.amber)
                    } else {
                        Chip(text: L("home.offline"), systemImage: "person.2.fill", tint: Theme.secondary)
                    }
                    Chip(text: model.engine.displayName, systemImage: "cpu")
                }
                .padding(.top, 14)
                ActionArea()
                    .padding(.top, 30)
                    .frame(maxWidth: 520, alignment: .leading)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            StatusColumn().frame(width: 300)
        }
        .padding(.horizontal, 48)
        .padding(.bottom, 26)
        .overlay(alignment: .bottomLeading) { Footer().padding(.horizontal, 48).padding(.bottom, 14) }
        .animation(.easeInOut(duration: 0.25), value: model.activity)
        .animation(.easeInOut(duration: 0.25), value: model.countdown)
    }
}

/// The Play button, or what replaces it: the countdown, the steps before the
/// start, or the game while it runs.
private struct ActionArea: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.session {
            Panel {
                HStack(spacing: 16) {
                    ZStack {
                        Circle().fill(Theme.success.opacity(0.15)).frame(width: 44, height: 44)
                        Image(systemName: "gamecontroller.fill").foregroundStyle(Theme.success)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("running.title")).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                        TimelineView(.periodic(from: session.started, by: 1)) { context in
                            Text(L("running.detail", ByteFormat.duration(context.date.timeIntervalSince(session.started))))
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary)
                        }
                    }
                    Spacer()
                    Button(L("running.show")) { model.showGame() }.buttonStyle(SecondaryButtonStyle())
                    Menu {
                        Button(L("running.quit")) { model.stopGame() }
                        Button(L("running.forceQuit")) { model.stopGame(force: true) }
                        Divider()
                        Button(L("notice.showLog")) { model.open(session.plan.log) }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 16))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
        } else if let activity = model.activity {
            Panel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(activity.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        Spacer()
                        switch activity.action {
                        case .cancel: Button(L("common.cancel")) { model.cancelActivity() }.buttonStyle(GhostButtonStyle())
                        case .skipSteamWait: Button(L("activity.waitingSteam.skip")) { model.skipWaitingForSteam() }
                            .buttonStyle(SecondaryButtonStyle())
                        case nil: EmptyView()
                        }
                    }
                    if let detail = activity.detail {
                        Text(detail).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if activity.fraction != nil {
                        MetalProgressBar(value: activity.fraction, height: 6)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Button {
                        model.play()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "play.fill")
                            Text(model.countdown.map { L("home.playIn", $0) } ?? L("home.play"))
                                .monospacedDigit()
                        }
                        .frame(minWidth: 190)
                    }
                    .buttonStyle(PrimaryButtonStyle(large: true))
                    .keyboardShortcut(.defaultAction)
                    if model.countdown != nil {
                        Button(L("common.cancel")) { model.cancelCountdown() }.buttonStyle(SecondaryButtonStyle())
                    }
                }
                Text(model.playsOnline ? L("home.onlineNote") : L("home.offlineNote"))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What stands where: the game, Steam, the app, the library entry.
private struct StatusColumn: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            Panel(padding: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("home.status")).font(Theme.label).tracking(1.6).foregroundStyle(Theme.tertiary)
                    StatusLine(icon: "shippingbox.fill", title: L("home.status.game"),
                               value: model.installation.build.map { L("home.build", $0) } ?? "—")
                    StatusLine(icon: "person.crop.circle.fill", title: "Steam", value: steamText)
                    StatusLine(icon: "sparkles", title: "CS2 Metal", value: appText, tint: appTint)
                    if case .available = model.appUpdate, !model.isBusy {
                        HStack(spacing: 8) {
                            Button(L("update.install")) { model.updateAppNow() }.buttonStyle(PrimaryButtonStyle())
                            Button(L("update.notes")) { model.openReleasePage() }.buttonStyle(GhostButtonStyle())
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Panel(padding: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "books.vertical.fill").foregroundStyle(Theme.accentGradient)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("home.library")).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                        Text(model.shortcutAdded ? L("home.library.added") : L("home.library.detail"))
                            .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if !model.shortcutAdded {
                        Button(L("home.library.add")) { Task { await model.addToSteam() } }
                            .buttonStyle(SecondaryButtonStyle()).disabled(model.isBusy || model.shortcutBusy)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 28)
        .onAppear {
            guard !model.isSnapshot else { return }
            model.shortcutAdded = SteamShortcuts.isListed(userdata: model.steamPaths.userdata, exe: Bundle.main.bundleURL.path)
        }
    }

    private var steamText: String {
        switch model.steam.status {
        case .notInstalled, .notSetUp: return L("home.status.steamMissing")
        case .noAccount: return L("home.status.steamSignIn")
        case .ready: return model.steam.isRunning ? L("home.status.steamRunning") : L("home.status.steamOpens")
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

    private var appTint: Color {
        if case .available = model.appUpdate { return Theme.amber }
        return Theme.secondary
    }
}

private struct StatusLine: View {
    var icon: String
    var title: String
    var value: String
    var tint: Color = Theme.secondary

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Theme.tertiary).frame(width: 16)
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text)
            Spacer(minLength: 6)
            Text(value).font(.system(size: 12)).foregroundStyle(tint).lineLimit(1).truncationMode(.middle)
        }
    }
}

private struct Footer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            Button(L("home.logs")) { model.openLogs() }.buttonStyle(GhostButtonStyle())
            Text("·").foregroundStyle(Theme.tertiary)
            Button(L("home.dataFolder")) { model.openDataFolder() }.buttonStyle(GhostButtonStyle())
            Text("·").foregroundStyle(Theme.tertiary)
            Button(L("home.help")) {
                if let repository = AppVersion.repository, let url = URL(string: "https://github.com/\(repository)#readme") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(GhostButtonStyle())
            Spacer()
            Text(L("home.disclaimer")).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
        }
    }
}
