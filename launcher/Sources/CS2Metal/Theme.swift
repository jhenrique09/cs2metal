import CS2MetalKit
import SwiftUI

/// The app follows the system: its appearance, its accent colour, its controls.
/// What it adds is a few colours for states and the game's own icon.
enum Theme {
    static let success = Color.green
    static let warning = Color.orange
    static let failure = Color.red

    /// The main window's size on each screen: the launcher needs less room
    /// than the setup's pages.
    static func window(for screen: AppModel.Screen) -> CGSize {
        screen == .home ? CGSize(width: 720, height: 430) : CGSize(width: 760, height: 540)
    }
}

/// How a check or a step stands, as the system's symbols say it.
struct StatusIcon: View {
    enum Kind: Equatable { case done, pending, working, warning, failed, info }
    var kind: Kind

    var body: some View {
        Group {
            switch kind {
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.failure)
            case .info: Image(systemName: "pause.circle.fill").foregroundStyle(.secondary)
            case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
            case .working: ProgressView().controlSize(.small)
            }
        }
        .font(.system(size: 15))
        .frame(width: 20, height: 20)
    }
}

/// The game's icon, read from the player's own installation (the file the
/// Steam shortcut uses), or the app's icon before the game is there.
struct GameIcon: View {
    @Environment(AppModel.self) private var model
    var size: CGFloat

    var body: some View {
        Image(nsImage: GameIcon.image(at: model.layout.gameIconBitmap) ?? Artwork.iconImage(size: size * 2))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
    }

    @MainActor private static var cache: [URL: NSImage] = [:]

    @MainActor static func image(at url: URL) -> NSImage? {
        if let image = cache[url] { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache[url] = image
        return image
    }
}

/// A title with a line under it, at the head of a page.
struct PageHeader: View {
    var eyebrow: String?
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let eyebrow {
                Text(eyebrow).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(title).font(.title.weight(.semibold))
            if let subtitle {
                Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The buttons at the foot of a page, under a hairline, as in an assistant.
struct BottomBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) { content }
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
    }
}

/// A row of a form: a title, a line under it, and a control on the right.
struct DetailRow<Trailing: View>: View {
    var title: String
    var detail: String?
    var detailColor: Color?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        LabeledContent {
            trailing
        } label: {
            Text(title)
            if let detail {
                Text(detail).foregroundStyle(detailColor ?? .secondary)
            }
        }
    }
}

extension DetailRow where Trailing == EmptyView {
    init(title: String, detail: String? = nil, detailColor: Color? = nil) {
        self.init(title: title, detail: detail, detailColor: detailColor) { EmptyView() }
    }
}
