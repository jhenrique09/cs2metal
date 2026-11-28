import CS2MetalKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var prefs = model.prefs
        VStack(spacing: 0) {
            HStack {
                Text(L("settings.title")).font(Theme.title(20)).foregroundStyle(Theme.text)
                Spacer()
                Button(L("common.done")) { dismiss() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            Divider().overlay(Theme.panelStroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    section(L("settings.section.general")) {
                        row(L("settings.language")) {
                            Picker("", selection: Binding(get: { model.prefs.language }, set: { model.setLanguage($0) })) {
                                ForEach(AppLanguage.allCases, id: \.self) { Text($0.nativeName).tag($0) }
                            }
                            .labelsHidden().frame(width: 200)
                        }
                        OptionToggle(isOn: $prefs.autoStart, title: L("settings.autoStart"), detail: L("settings.autoStart.detail"))
                        OptionToggle(isOn: $prefs.autoUpdateApp, title: L("settings.autoUpdate"), detail: L("settings.autoUpdate.detail"))
                        HStack {
                            Text(updateText).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            Spacer()
                            Button(L("settings.checkNow")) { Task { await model.checkAppUpdate(force: true) } }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                    section(L("settings.section.game")) {
                        row(L("settings.mode")) {
                            Picker("", selection: $prefs.online) {
                                Text(L("settings.mode.online")).tag(true)
                                Text(L("settings.mode.offline")).tag(false)
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                            .disabled(model.engine == .native)
                        }
                        Text(model.engine == .native ? L("settings.mode.nativeNote")
                            : prefs.online ? L("settings.mode.onlineNote") : L("settings.mode.offlineNote"))
                            .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.bundle.engines.count > 1 {
                            row(L("settings.engine")) {
                                Picker("", selection: $prefs.engine) {
                                    ForEach(model.bundle.engines, id: \.self) { Text($0.displayName).tag($0) }
                                }
                                .labelsHidden().frame(width: 260)
                            }
                            Text(model.engine.summary).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        OptionToggle(isOn: $prefs.overlay, title: L("settings.overlay"), detail: L("settings.overlay.detail"))
                            .disabled(model.engine == .native)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("settings.launchOptions")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                            TextField("+fps_max 0", text: $prefs.launchOptions)
                                .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                            Text(L("settings.launchOptions.detail")).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                        }
                    }
                    section(L("settings.section.files")) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("settings.location")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                                Text((model.layout.home.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                            Button(L("settings.reveal")) { model.openDataFolder() }.buttonStyle(SecondaryButtonStyle())
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("settings.repair")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                                Text(L("settings.repair.detail")).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Button(L("settings.repair.button")) { model.repairGame() }.buttonStyle(SecondaryButtonStyle())
                                .disabled(model.isBusy)
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("home.library")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                                Text(model.shortcutAdded ? L("home.library.added") : L("home.library.detail"))
                                    .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                            Button(model.shortcutAdded ? L("settings.library.again") : L("home.library.add")) {
                                Task { await model.addToSteam() }
                            }
                            .buttonStyle(SecondaryButtonStyle()).disabled(model.isBusy || model.shortcutBusy)
                        }
                    }
                    section(L("settings.section.about")) {
                        Text(L("settings.about", AppVersion.current, AppVersion.commit ?? "—"))
                            .font(.system(size: 12)).foregroundStyle(Theme.secondary).textSelection(.enabled)
                        Text(L("welcome.disclaimer")).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(24)
            }
        }
        .frame(width: 600, height: 620)
        .background(MetalBackground())
        .preferredColorScheme(.dark)
        .tint(Theme.amber)
    }

    private var updateText: String {
        switch model.appUpdate {
        case .checking: return L("update.checking")
        case let .available(release): return L("update.available", release.version?.description ?? release.tagName)
        case .upToDate: return L("update.upToDate", AppVersion.current)
        case let .failed(message): return L("update.checkFailed", message)
        case .installing: return L("update.installing")
        case .idle: return L("home.status.version", AppVersion.current)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(Theme.label).tracking(1.6).foregroundStyle(Theme.tertiary)
            Panel(padding: 16) {
                VStack(alignment: .leading, spacing: 14) { content() }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            Spacer()
            control()
        }
    }
}

/// Asked before the first online start: what playing online through this
/// host risks, and the choice to play offline instead.
struct OnlineRiskView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.shield.fill").font(.system(size: 26)).foregroundStyle(Theme.warning)
                Text(L("risk.title")).font(Theme.title(20)).foregroundStyle(Theme.text)
            }
            Text(L("risk.body")).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true).lineSpacing(2)
            VStack(alignment: .leading, spacing: 8) {
                Bullet(text: L("risk.point.vac"))
                Bullet(text: L("risk.point.account"))
                Bullet(text: L("risk.point.offline"))
            }
            HStack {
                Button(L("common.cancel")) { dismiss() }.buttonStyle(GhostButtonStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("risk.offline")) { model.acceptOnlineRisk(online: false) }.buttonStyle(SecondaryButtonStyle())
                Button(L("risk.online")) { model.acceptOnlineRisk(online: true) }.buttonStyle(PrimaryButtonStyle())
            }
            .padding(.top, 6)
        }
        .padding(26)
        .frame(width: 520)
        .background(MetalBackground())
        .preferredColorScheme(.dark)
    }
}

private struct Bullet: View {
    var text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(Theme.amber).frame(width: 5, height: 5).offset(y: -2)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.text.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
