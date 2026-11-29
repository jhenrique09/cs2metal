import CS2MetalKit
import SwiftUI

/// The first run: welcome, what this Mac needs, the download, and the end.
struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.setupStep {
            case .welcome: WelcomeStep()
            case .requirements: RequirementsStep()
            case .install: InstallStepView()
            case .ready: ReadyStep()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.2), value: model.setupStep)
    }
}

/// "Step 2 of 4", over each page after the welcome.
private func stepLabel(_ step: AppModel.SetupStep) -> String {
    L("setup.stepOf", step.rawValue + 1, AppModel.SetupStep.allCases.count)
}

struct WelcomeStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 14) {
                Image(nsImage: Artwork.iconImage(size: 256)).resizable().frame(width: 104, height: 104)
                Text(L("welcome.title")).font(.largeTitle.weight(.semibold)).multilineTextAlignment(.center)
                Text(L("welcome.body")).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 520).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                Label(L("welcome.feature.steam"), systemImage: "arrow.down.circle")
                Label(L("welcome.feature.metal"), systemImage: "cpu")
                Label(L("welcome.feature.updates"), systemImage: "arrow.triangle.2.circlepath")
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.top, 22)
            Button(L("welcome.start")) { model.goTo(.requirements) }
                .buttonStyle(.borderedProminent)
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 26)
            Spacer(minLength: 0)
            Text(L("welcome.disclaimer")).font(.footnote).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center).frame(maxWidth: 560)
                .padding(.bottom, 18)
        }
        .padding(.horizontal, 40)
    }
}

struct RequirementsStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let r = model.requirements
        VStack(spacing: 0) {
            PageHeader(eyebrow: stepLabel(.requirements), title: L("requirements.title"), subtitle: L("requirements.subtitle"))
                .padding(.horizontal, 28).padding(.top, 22)
            Form {
                Section {
                    row(status: r.appleSilicon && r.system ? .done : .failed, title: L("requirements.mac"),
                        detail: r.appleSilicon && r.system
                            ? L("requirements.mac.ok", SystemCheck.chip, SystemCheck.systemVersion)
                            : L("requirements.mac.no")) { EmptyView() }
                    spaceRow(r)
                    steamRow(r)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            BottomBar {
                Button(L("common.back")) { model.goTo(.welcome) }
                Spacer()
                if !r.met {
                    Text(L("requirements.waiting")).font(.callout).foregroundStyle(.secondary)
                }
                Button(model.installation.game ? L("requirements.continueExisting") : L("requirements.continue")) {
                    model.beginInstall()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!r.met)
                .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { model.watchRequirements() }
    }

    private func row<Trailing: View>(status: StatusIcon.Kind, title: String, detail: String,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            StatusIcon(kind: status)
            DetailRow(title: title, detail: detail, trailing: trailing)
        }
    }

    @ViewBuilder private func spaceRow(_ r: Requirements) -> some View {
        let path = (model.layout.home.path as NSString).abbreviatingWithTildeInPath
        row(status: r.free == nil ? .working : r.spaceOK ? .done : .warning,
            title: L("requirements.space"),
            detail: model.installation.game
                ? L("requirements.space.existing", path)
                : L("requirements.space.detail", ByteFormat.string(r.needed), ByteFormat.string(r.free ?? 0), path)) {
            Button(L("requirements.location.change")) { model.chooseLocation() }
        }
    }

    @ViewBuilder private func steamRow(_ r: Requirements) -> some View {
        switch r.steam {
        case .notInstalled:
            row(status: .warning, title: L("requirements.steam"), detail: L("requirements.steam.missing")) {
                if let progress = model.steamInstall {
                    HStack(spacing: 8) {
                        ProgressView(value: progress).frame(width: 90)
                        Text(L("requirements.steam.installing")).foregroundStyle(.secondary)
                    }
                } else {
                    Button(L("requirements.steam.install")) { model.installSteam() }
                }
            }
        case .notSetUp, .noAccount:
            row(status: .warning, title: L("requirements.steam"),
                detail: r.steam == .notSetUp ? L("requirements.steam.setup") : L("requirements.steam.signIn")) {
                Button(r.steamRunning ? L("requirements.steam.show") : L("requirements.steam.open")) { model.openSteam() }
            }
        case .ready:
            row(status: .done, title: L("requirements.steam"), detail: L("requirements.steam.ok")) { EmptyView() }
        }
    }
}

struct InstallStepView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(eyebrow: stepLabel(.install), title: L("install.title"), subtitle: L("install.subtitle"))
                .padding(.horizontal, 28).padding(.top, 22)
            Form {
                Section {
                    ForEach(InstallStepID.allCases) { id in
                        InstallRow(id: id, step: model.steps[id] ?? InstallStep())
                    }
                } footer: {
                    Text(L("install.note")).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            BottomBar {
                Spacer()
                if isWorking {
                    Button(L("install.pause")) { model.pauseInstall() }
                } else if hasStopped {
                    Button(L("common.back")) { model.goTo(.requirements) }
                    Button(L("install.resume")) { model.beginInstall() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var isWorking: Bool { model.steps.values.contains { $0.state == .working } }
    private var hasStopped: Bool {
        model.steps.values.contains {
            if case .failed = $0.state { return true }
            return $0.state == .paused
        }
    }
}

private struct InstallRow: View {
    var id: InstallStepID
    var step: InstallStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            StatusIcon(kind: kind)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                    Spacer()
                    if step.state == .working, let fraction = step.fraction {
                        Text(percent(fraction)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if step.state == .working {
                    if let fraction = step.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Text(detailText).font(.callout).monospacedDigit().foregroundStyle(detailColor)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }

    private var kind: StatusIcon.Kind {
        switch step.state {
        case .pending: return .pending
        case .working: return .working
        case .paused: return .info
        case .done: return .done
        case .failed: return .failed
        }
    }

    private var title: String {
        switch id {
        case .steamcmd: return L("install.step.steamcmd")
        case .game: return L("install.step.game")
        case .runtime: return L("install.step.runtime")
        case .prepare: return L("install.step.prepare")
        }
    }

    private var detailText: String {
        switch step.state {
        case let .failed(message): return message
        case .paused: return L("install.paused")
        default:
            if let detail = step.detail { return detail }
            switch id {
            case .steamcmd: return L("install.step.steamcmd.detail")
            case .game: return L("install.step.game.detail")
            case .runtime: return L("install.step.runtime.detail")
            case .prepare: return L("install.step.prepare.detail")
            }
        }
    }

    private var detailColor: Color {
        if case .failed = step.state { return Theme.failure }
        return .secondary
    }

    private func percent(_ f: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .percent
        formatter.maximumFractionDigits = f < 0.1 ? 1 : 0
        formatter.locale = Localizer.shared.language.locale
        return formatter.string(from: NSNumber(value: f)) ?? ""
    }
}

struct ReadyStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.prefs
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                GameIcon(size: 64)
                PageHeader(eyebrow: stepLabel(.ready), title: L("ready.title"),
                           subtitle: L("ready.body", model.installation.build ?? "?"))
            }
            .padding(.horizontal, 28).padding(.top, 22)
            Form {
                Section {
                    Toggle(isOn: model.shortcutAdded ? .constant(true) : $model.addToSteamAtFinish) {
                        Text(L("ready.steam"))
                        Text(model.shortcutAdded ? L("ready.steam.done") : L("ready.steam.detail"))
                    }
                    .disabled(model.shortcutAdded)
                    Toggle(isOn: $prefs.autoStart) {
                        Text(L("settings.autoStart"))
                        Text(L("settings.autoStart.detail"))
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            BottomBar {
                Spacer()
                Button(L("ready.later")) { model.finishSetup(play: false) }
                Button(L("ready.play")) { model.finishSetup(play: true) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
