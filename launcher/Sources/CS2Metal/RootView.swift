import CS2MetalKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            TopBar()
            Group {
                switch model.screen {
                case .placement: PlacementView()
                case .setup: SetupView()
                case .home: HomeView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The window has no title bar: the strip at the top sits beside the
        // window's buttons.
        .ignoresSafeArea(edges: .top)
        .frame(width: Theme.window(for: model.screen).width, height: Theme.window(for: model.screen).height)
        .background(.background)
        .overlay(alignment: .top) {
            if let notice = model.notice {
                NoticeBanner(notice: notice)
                    .padding(.top, 12)
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.screen)
        .animation(.easeInOut(duration: 0.25), value: model.notice)
        .sheet(isPresented: $model.showSettings) { SettingsView().environment(model) }
        .sheet(isPresented: $model.showOnlineRisk) { OnlineRiskView().environment(model) }
        .onAppear { model.start() }
        // Rebuilt in the chosen language when it changes.
        .id(model.prefs.language)
    }
}

/// The strip beside the window's buttons: the language during the setup, the
/// settings on the home screen.
struct TopBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Spacer()
            if model.screen == .setup { LanguageMenu() }
            if model.screen == .home {
                Button {
                    model.showSettings = true
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 14))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(L("settings.title"))
            }
        }
        .padding(.leading, 80)
        .padding(.trailing, 16)
        .frame(height: 38)
    }
}

struct LanguageMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Picker(L("settings.language"), selection: Binding(get: { model.prefs.language }, set: { model.setLanguage($0) })) {
                ForEach(AppLanguage.allCases, id: \.self) { Text($0.nativeName).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(Localizer.shared.language == .portuguese ? "Português" : "English", systemImage: "globe")
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

struct NoticeBanner: View {
    @Environment(AppModel.self) private var model
    var notice: Notice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).fontWeight(.semibold)
                if let message = notice.message {
                    Text(message).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            if let log = notice.log {
                Button(L("notice.showLog")) { model.open(log) }
            }
            Button {
                model.notice = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help(L("common.close"))
        }
        .padding(12)
        .frame(maxWidth: 620)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .task(id: notice.id) {
            guard notice.kind != .error else { return }
            try? await Task.sleep(for: .seconds(8))
            if model.notice?.id == notice.id { model.notice = nil }
        }
    }

    private var icon: String {
        switch notice.kind {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch notice.kind {
        case .info: return .accentColor
        case .success: return Theme.success
        case .error: return Theme.failure
        }
    }
}

/// Shown when the app runs from its disk image or from where macOS put a
/// downloaded copy: it must live in Applications to update itself and to be
/// found by Steam.
struct PlacementView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            GameIcon(size: 104)
            Text(L("placement.title")).font(.title2.weight(.semibold))
            Text(L("placement.body")).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 460)
            Button(L("placement.move")) { model.moveToApplications() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 6)
            Spacer()
        }
        .padding(40)
    }
}
