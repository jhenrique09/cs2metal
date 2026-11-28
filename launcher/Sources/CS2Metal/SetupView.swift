import CS2MetalKit
import SwiftUI

/// The first run: welcome, what this Mac needs, the download, and the end.
struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            StepIndicator(current: model.setupStep)
                .padding(.top, 6)
                .padding(.bottom, 18)
            Group {
                switch model.setupStep {
                case .welcome: WelcomeStep()
                case .requirements: RequirementsStep()
                case .install: InstallStepView()
                case .ready: ReadyStep()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .opacity))
        }
        .padding(.horizontal, 48)
        .padding(.bottom, 28)
        .animation(.easeInOut(duration: 0.3), value: model.setupStep)
    }
}

struct StepIndicator: View {
    var current: AppModel.SetupStep

    var body: some View {
        HStack(spacing: 10) {
            ForEach(AppModel.SetupStep.allCases, id: \.self) { step in
                HStack(spacing: 8) {
                    ZStack {
                        Circle().fill(step.rawValue <= current.rawValue ? AnyShapeStyle(Theme.accentGradient)
                            : AnyShapeStyle(Color.white.opacity(0.08)))
                        if step.rawValue < current.rawValue {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.black.opacity(0.8))
                        } else {
                            Text("\(step.rawValue + 1)").font(.system(size: 10, weight: .bold))
                                .foregroundStyle(step == current ? .black.opacity(0.8) : Theme.tertiary)
                        }
                    }
                    .frame(width: 20, height: 20)
                    Text(title(step)).font(.system(size: 12, weight: step == current ? .semibold : .regular))
                        .foregroundStyle(step == current ? Theme.text : Theme.tertiary)
                }
                if step != AppModel.SetupStep.allCases.last {
                    Rectangle().fill(step.rawValue < current.rawValue ? Theme.amber.opacity(0.6) : Color.white.opacity(0.1))
                        .frame(width: 34, height: 1)
                }
            }
        }
    }

    private func title(_ step: AppModel.SetupStep) -> String {
        switch step {
        case .welcome: return L("setup.step.welcome")
        case .requirements: return L("setup.step.requirements")
        case .install: return L("setup.step.install")
        case .ready: return L("setup.step.ready")
        }
    }
}

struct WelcomeStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .center, spacing: 44) {
            VStack(alignment: .leading, spacing: 18) {
                Text(L("welcome.kicker")).font(Theme.label).tracking(2).foregroundStyle(Theme.amber)
                Text(L("welcome.title")).font(Theme.title(38)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("welcome.body")).font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true).lineSpacing(2)
                VStack(alignment: .leading, spacing: 12) {
                    Feature(icon: "arrow.down.circle.fill", text: L("welcome.feature.steam"))
                    Feature(icon: "cpu.fill", text: L("welcome.feature.metal"))
                    Feature(icon: "arrow.triangle.2.circlepath.circle.fill", text: L("welcome.feature.updates"))
                }
                .padding(.top, 4)
                HStack(spacing: 12) {
                    Button(L("welcome.start")) { model.goTo(.requirements) }
                        .buttonStyle(PrimaryButtonStyle(large: true))
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 10)
                Text(L("welcome.disclaimer")).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }
            .frame(maxWidth: 470, alignment: .leading)
            Spacer(minLength: 0)
            ZStack {
                Circle().fill(RadialGradient(colors: [Theme.amber.opacity(0.28), .clear], center: .center,
                                             startRadius: 10, endRadius: 190))
                    .frame(width: 380, height: 380)
                Image(nsImage: Artwork.iconImage(size: 256)).resizable().frame(width: 230, height: 230)
                    .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

private struct Feature: View {
    var icon: String
    var text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Theme.accentGradient).frame(width: 22)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.text.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct RequirementRow<Trailing: View>: View {
    var status: StatusIcon.Kind
    var title: String
    var detail: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            StatusIcon(kind: status)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.vertical, 11)
    }
}

struct RequirementsStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let r = model.requirements
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("requirements.title")).font(Theme.title(26)).foregroundStyle(Theme.text)
                Text(L("requirements.subtitle")).font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            Panel(padding: 6) {
                VStack(spacing: 0) {
                    RequirementRow(status: r.appleSilicon && r.system ? .done : .failed,
                                   title: L("requirements.mac"),
                                   detail: r.appleSilicon && r.system
                                       ? L("requirements.mac.ok", SystemCheck.chip, SystemCheck.systemVersion)
                                       : L("requirements.mac.no")) { EmptyView() }
                    Divider().overlay(Theme.panelStroke)
                    rosettaRow(r)
                    Divider().overlay(Theme.panelStroke)
                    spaceRow(r)
                    Divider().overlay(Theme.panelStroke)
                    steamRow(r)
                }
                .padding(.horizontal, 12)
            }
            Spacer(minLength: 0)
            HStack {
                Button(L("common.back")) { model.goTo(.welcome) }.buttonStyle(SecondaryButtonStyle())
                Spacer()
                if !r.met(engine: model.engine) {
                    Text(L("requirements.waiting")).font(.system(size: 12)).foregroundStyle(Theme.tertiary)
                }
                Button(model.installation.game ? L("requirements.continueExisting") : L("requirements.continue")) {
                    model.beginInstall()
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!r.met(engine: model.engine))
                .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { model.watchRequirements() }
    }

    @ViewBuilder private func rosettaRow(_ r: Requirements) -> some View {
        let needed = model.engine == .rosetta
        RequirementRow(status: r.rosetta ? .done : needed ? .warning : .info,
                       title: L("requirements.rosetta"),
                       detail: r.rosetta ? L("requirements.rosetta.ok")
                           : needed ? L("requirements.rosetta.missing") : L("requirements.rosetta.native")) {
            if !r.rosetta {
                HStack(spacing: 8) {
                    if model.bundle.engines.contains(.native), needed {
                        Button(L("requirements.rosetta.useNative")) { model.prefs.engine = .native }
                            .buttonStyle(GhostButtonStyle())
                    }
                    Button(model.rosettaBusy ? L("requirements.rosetta.installing") : L("requirements.rosetta.install")) {
                        model.installRosetta()
                    }
                    .buttonStyle(SecondaryButtonStyle()).disabled(model.rosettaBusy)
                }
            }
        }
    }

    @ViewBuilder private func spaceRow(_ r: Requirements) -> some View {
        let path = (model.layout.home.path as NSString).abbreviatingWithTildeInPath
        RequirementRow(status: r.free == nil ? .working : r.spaceOK ? .done : .warning,
                       title: L("requirements.space"),
                       detail: model.installation.game
                           ? L("requirements.space.existing", path)
                           : L("requirements.space.detail", ByteFormat.string(r.needed), ByteFormat.string(r.free ?? 0), path)) {
            Button(L("requirements.location.change")) { model.chooseLocation() }.buttonStyle(SecondaryButtonStyle())
        }
    }

    @ViewBuilder private func steamRow(_ r: Requirements) -> some View {
        switch r.steam {
        case .notInstalled:
            RequirementRow(status: .warning, title: L("requirements.steam"), detail: L("requirements.steam.missing")) {
                if let progress = model.steamInstall {
                    HStack(spacing: 10) {
                        MetalProgressBar(value: progress).frame(width: 90)
                        Text(L("requirements.steam.installing")).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                } else {
                    Button(L("requirements.steam.install")) { model.installSteam() }.buttonStyle(SecondaryButtonStyle())
                }
            }
        case .notSetUp, .noAccount:
            RequirementRow(status: .warning, title: L("requirements.steam"),
                           detail: r.steam == .notSetUp ? L("requirements.steam.setup") : L("requirements.steam.signIn")) {
                Button(r.steamRunning ? L("requirements.steam.show") : L("requirements.steam.open")) { model.openSteam() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        case .ready:
            RequirementRow(status: .done, title: L("requirements.steam"), detail: L("requirements.steam.ok")) { EmptyView() }
        }
    }
}

struct InstallStepView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("install.title")).font(Theme.title(26)).foregroundStyle(Theme.text)
                Text(L("install.subtitle")).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Panel(padding: 6) {
                VStack(spacing: 0) {
                    ForEach(InstallStepID.allCases) { id in
                        InstallRow(id: id, step: model.steps[id] ?? InstallStep())
                        if id != InstallStepID.allCases.last { Divider().overlay(Theme.panelStroke) }
                    }
                }
                .padding(.horizontal, 12)
            }
            Text(L("install.note")).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                if isWorking {
                    Button(L("install.pause")) { model.pauseInstall() }.buttonStyle(SecondaryButtonStyle())
                } else if hasStopped {
                    Button(L("common.back")) { model.goTo(.requirements) }.buttonStyle(SecondaryButtonStyle())
                    Button(L("install.resume")) { model.beginInstall() }.buttonStyle(PrimaryButtonStyle())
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
        HStack(alignment: .top, spacing: 14) {
            StatusIcon(kind: kind).padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    Spacer()
                    if step.state == .working, let fraction = step.fraction {
                        Text(percent(fraction)).font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.amber)
                    }
                }
                Text(detailText).font(.system(size: 12).monospacedDigit()).foregroundStyle(detailColor)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if step.state == .working {
                    MetalProgressBar(value: step.fraction, height: 6).padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 12)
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
        return Theme.secondary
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
        HStack(alignment: .center, spacing: 40) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 22)).foregroundStyle(Theme.success)
                    Text(L("ready.kicker")).font(Theme.label).tracking(2).foregroundStyle(Theme.success)
                }
                Text(L("ready.title")).font(Theme.title(34)).foregroundStyle(Theme.text)
                Text(L("ready.body", model.installation.build ?? "?")).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Panel(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        OptionToggle(isOn: model.shortcutAdded ? .constant(true) : $model.addToSteamAtFinish,
                                     title: L("ready.steam"),
                                     detail: model.shortcutAdded ? L("ready.steam.done") : L("ready.steam.detail"))
                            .disabled(model.shortcutAdded)
                        OptionToggle(isOn: $prefs.autoStart, title: L("settings.autoStart"),
                                     detail: L("settings.autoStart.detail"))
                    }
                }
                HStack(spacing: 12) {
                    Button {
                        model.finishSetup(play: true)
                    } label: {
                        Label(L("ready.play"), systemImage: "play.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(large: true))
                    .keyboardShortcut(.defaultAction)
                    Button(L("ready.later")) { model.finishSetup(play: false) }.buttonStyle(SecondaryButtonStyle())
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: 520, alignment: .leading)
            Spacer(minLength: 0)
            Image(nsImage: Artwork.iconImage(size: 256)).resizable().frame(width: 200, height: 200)
                .shadow(color: Theme.amber.opacity(0.25), radius: 40)
        }
        .frame(maxHeight: .infinity)
    }
}

struct OptionToggle: View {
    @Binding var isOn: Bool
    var title: String
    var detail: String

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}
