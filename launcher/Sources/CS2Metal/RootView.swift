import CS2MetalKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .top) {
            MetalBackground()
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
                .transition(.opacity)
            }
            if let notice = model.notice {
                NoticeBanner(notice: notice)
                    .padding(.top, 54)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.screen)
        .animation(.spring(duration: 0.35), value: model.notice)
        .preferredColorScheme(.dark)
        .tint(Theme.amber)
        .sheet(isPresented: $model.showSettings) { SettingsView().environment(model) }
        .sheet(isPresented: $model.showOnlineRisk) { OnlineRiskView().environment(model) }
        .onAppear { model.start() }
        // Rebuilt in the chosen language when it changes.
        .id(model.prefs.language)
    }
}

/// The strip under the window's buttons: the wordmark, and on the home screen
/// the settings.
struct TopBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Wordmark()
            Spacer()
            if model.screen == .setup {
                LanguageMenu()
            }
            if model.screen == .home {
                Button {
                    model.showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill").font(.system(size: 15))
                }
                .buttonStyle(GhostButtonStyle())
                .help(L("settings.title"))
                .keyboardShortcut(",", modifiers: .command)
            }
        }
        .padding(.leading, 84)
        .padding(.trailing, 22)
        .frame(height: 52)
    }
}

struct LanguageMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            ForEach(AppLanguage.allCases, id: \.self) { language in
                Button {
                    model.setLanguage(language)
                } label: {
                    if model.prefs.language == language { Label(language.nativeName, systemImage: "checkmark") }
                    else { Text(language.nativeName) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                Text(Localizer.shared.language == .portuguese ? "Português" : "English")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct NoticeBanner: View {
    @Environment(AppModel.self) private var model
    var notice: Notice

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                if let message = notice.message {
                    Text(message).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            if let log = notice.log {
                Button(L("notice.showLog")) { model.open(log) }.buttonStyle(SecondaryButtonStyle())
            }
            Button {
                model.notice = nil
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
            }
            .buttonStyle(GhostButtonStyle())
        }
        .padding(14)
        .frame(maxWidth: 640)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.ultraThinMaterial))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.35)))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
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
        case .info: return Theme.amber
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
        VStack(spacing: 22) {
            Spacer()
            ZStack {
                Image(nsImage: Artwork.iconImage(size: 128)).resizable().frame(width: 128, height: 128)
                Image(systemName: "arrow.down.right.circle.fill")
                    .font(.system(size: 36)).foregroundStyle(Theme.amber)
                    .background(Circle().fill(Theme.ink).padding(4))
                    .offset(x: 50, y: 48)
            }
            Text(L("placement.title")).font(Theme.title(28)).foregroundStyle(Theme.text)
            Text(L("placement.body")).font(.system(size: 14)).foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 520)
            Button(L("placement.move")) { model.moveToApplications() }
                .buttonStyle(PrimaryButtonStyle(large: true))
            Spacer()
        }
        .padding(40)
    }
}
