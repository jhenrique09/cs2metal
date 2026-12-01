import CS2MetalKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var prefs = model.prefs
        VStack(spacing: 0) {
            Form {
                Section(L("settings.section.general")) {
                    Picker(L("settings.language"), selection: Binding(get: { model.prefs.language }, set: { model.setLanguage($0) })) {
                        ForEach(AppLanguage.allCases, id: \.self) { Text($0.nativeName).tag($0) }
                    }
                    Toggle(isOn: $prefs.autoUpdateApp) {
                        Text(L("settings.autoUpdate"))
                        Text(L("settings.autoUpdate.detail"))
                    }
                    LabeledContent {
                        Button(L("settings.checkNow")) { Task { await model.checkAppUpdate(force: true) } }
                    } label: {
                        Text(updateText)
                    }
                }
                Section {
                    Picker(L("settings.mode"), selection: $prefs.online) {
                        Text(L("settings.mode.online")).tag(true)
                        Text(L("settings.mode.offline")).tag(false)
                    }
                    Toggle(isOn: $prefs.overlay) {
                        Text(L("settings.overlay"))
                        Text(L("settings.overlay.detail"))
                    }
                    Toggle(isOn: $prefs.asyncPipelines) {
                        Text(L("settings.asyncPipelines"))
                        Text(L("settings.asyncPipelines.detail"))
                    }
                    LabeledContent(L("settings.launchOptions")) {
                        TextField(L("settings.launchOptions"), text: $prefs.launchOptions, prompt: Text("+fps_max 0"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .font(.body.monospaced())
                    }
                } header: {
                    Text(L("settings.section.game"))
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(prefs.online ? L("settings.mode.onlineNote") : L("settings.mode.offlineNote"))
                        Text(L("settings.launchOptions.detail"))
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Section(L("settings.section.files")) {
                    DetailRow(title: L("settings.location"),
                              detail: (model.layout.home.path as NSString).abbreviatingWithTildeInPath) {
                        Button(L("settings.reveal")) { model.openDataFolder() }
                    }
                    DetailRow(title: L("settings.repair"), detail: L("settings.repair.detail")) {
                        Button(L("settings.repair.button")) { model.repairGame() }.disabled(model.isBusy)
                    }
                    if model.bundle.hasShaderCache {
                        DetailRow(title: L("settings.shaders"), detail: L("settings.shaders.detail", model.mapTour.minutes)) {
                            Button(L("settings.shaders.button")) {
                                model.showSettings = false
                                model.recordMaps()
                            }
                            .disabled(model.isBusy || model.mapTour.maps.isEmpty)
                        }
                    }
                    DetailRow(title: L("home.library"),
                              detail: model.shortcutAdded ? L("home.library.added") : L("home.library.detail")) {
                        Button(model.shortcutAdded ? L("settings.library.again") : L("home.library.add")) {
                            Task { await model.addToSteam() }
                        }
                        .disabled(model.isBusy || model.shortcutBusy)
                    }
                }
                Section {
                    Text(L("settings.about", AppVersion.current, AppVersion.commit ?? "—"))
                        .textSelection(.enabled)
                } header: {
                    Text(L("settings.section.about"))
                } footer: {
                    Text(L("welcome.disclaimer")).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            BottomBar {
                Spacer()
                Button(L("common.done")) { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 560, height: 640)
        .background(.background)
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
}

/// Asked before the first online start: what playing online through this
/// host risks, and the choice to play offline instead.
struct OnlineRiskView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "exclamationmark.shield").font(.system(size: 32)).foregroundStyle(Theme.warning)
                Text(L("risk.title")).font(.title3.weight(.semibold))
                Text(L("risk.body")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach([L("risk.point.vac"), L("risk.point.account"), L("risk.point.offline")], id: \.self) { point in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").foregroundStyle(.secondary)
                            Text(point).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(24)
            BottomBar {
                Button(L("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("risk.offline")) { model.acceptOnlineRisk(online: false) }
                Button(L("risk.online")) { model.acceptOnlineRisk(online: true) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 500)
        .background(.background)
    }
}
