import CS2MetalKit
import SwiftUI

/// The app's look: dark brushed metal with an amber accent, the colours of
/// the emblem.
enum Theme {
    static let amber = Color(red: 1.00, green: 0.60, blue: 0.20)
    static let amberLight = Color(red: 1.00, green: 0.78, blue: 0.42)
    static let amberDeep = Color(red: 0.93, green: 0.38, blue: 0.09)
    static let ink = Color(red: 0.055, green: 0.06, blue: 0.07)
    static let panel = Color.white.opacity(0.045)
    static let panelStroke = Color.white.opacity(0.085)
    static let text = Color.white.opacity(0.94)
    static let secondary = Color.white.opacity(0.62)
    static let tertiary = Color.white.opacity(0.40)
    static let success = Color(red: 0.35, green: 0.85, blue: 0.55)
    static let warning = Color(red: 1.00, green: 0.75, blue: 0.30)
    static let failure = Color(red: 1.00, green: 0.42, blue: 0.40)

    static let accentGradient = LinearGradient(colors: [amberLight, amber, amberDeep],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)

    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .default) }
    static let label = Font.system(size: 11, weight: .semibold).width(.expanded)
}

/// The window's ground: graphite, a warm glow from the top left, faint strokes.
struct MetalBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.11, green: 0.12, blue: 0.14), Theme.ink],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Theme.amber.opacity(0.20), .clear], center: UnitPoint(x: 0.12, y: 0.0),
                           startRadius: 10, endRadius: 520)
            RadialGradient(colors: [Color(red: 0.35, green: 0.45, blue: 0.6).opacity(0.10), .clear],
                           center: UnitPoint(x: 1.0, y: 1.0), startRadius: 10, endRadius: 600)
            Canvas { context, size in
                var seed: UInt32 = 0x2545_F491
                var y: CGFloat = 0
                while y < size.height {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    let alpha = Double(seed >> 24) / 255 * 0.025
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(line, with: .color(.white.opacity(alpha)), lineWidth: 0.5)
                    y += 1.6
                }
            }
        }
        .ignoresSafeArea()
    }
}

/// A raised panel.
struct Panel<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.panelStroke))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 17 : 13, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, large ? 34 : 18)
            .frame(height: large ? 52 : 34)
            .background(
                RoundedRectangle(cornerRadius: large ? 14 : 10, style: .continuous)
                    .fill(Theme.accentGradient)
                    .shadow(color: Theme.amber.opacity(enabled ? (large ? 0.45 : 0.25) : 0), radius: large ? 18 : 8, y: 4)
            )
            .overlay(RoundedRectangle(cornerRadius: large ? 14 : 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(enabled ? 1 : 0.4)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.panelStroke))
            .opacity(enabled ? 1 : 0.4)
    }
}

struct GhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(configuration.isPressed ? Theme.text : Theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .contentShape(Rectangle())
    }
}

/// A circle that says how a check or a step stands.
struct StatusIcon: View {
    enum Kind: Equatable { case done, pending, working, warning, failed, info }
    var kind: Kind

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(kind == .pending ? 0.0 : 0.16))
            Circle().strokeBorder(color.opacity(kind == .pending ? 0.5 : 0.0), lineWidth: 1.5)
            switch kind {
            case .done: Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(color)
            case .warning: Image(systemName: "exclamationmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(color)
            case .failed: Image(systemName: "xmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(color)
            case .info: Image(systemName: "info").font(.system(size: 11, weight: .heavy)).foregroundStyle(color)
            case .working: ProgressView().controlSize(.small).scaleEffect(0.7)
            case .pending: EmptyView()
            }
        }
        .frame(width: 26, height: 26)
    }

    private var color: Color {
        switch kind {
        case .done: return Theme.success
        case .warning: return Theme.warning
        case .failed: return Theme.failure
        case .working, .info: return Theme.amber
        case .pending: return Theme.tertiary
        }
    }
}

/// A slim progress bar in the accent; a sweeping band when `value` is nil.
struct MetalProgressBar: View {
    var value: Double?
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                if let value {
                    Capsule().fill(Theme.accentGradient)
                        .frame(width: max(height, proxy.size.width * min(max(value, 0), 1)))
                        .animation(.easeOut(duration: 0.35), value: value)
                } else {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                        Capsule().fill(Theme.accentGradient)
                            .frame(width: proxy.size.width * 0.3)
                            .offset(x: proxy.size.width * (1.3 * t - 0.3))
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
    }
}

/// A small rounded tag, such as "ONLINE".
struct Chip: View {
    var text: String
    var systemImage: String?
    var tint: Color = Theme.secondary

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: 9, weight: .bold)) }
            Text(text.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.6)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Capsule().fill(tint.opacity(0.12)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
    }
}

/// The emblem, drawn by the same code as the app's icon.
struct Emblem: View {
    var size: CGFloat
    var body: some View {
        Image(nsImage: Artwork.emblemImage(size: size)).resizable().interpolation(.high).frame(width: size, height: size)
    }
}

struct Wordmark: View {
    var body: some View {
        HStack(spacing: 10) {
            Emblem(size: 30)
            HStack(spacing: 5) {
                Text("CS2").font(.system(size: 15, weight: .black)).foregroundStyle(Theme.text)
                Text("METAL").font(.system(size: 15, weight: .black)).foregroundStyle(Theme.accentGradient)
            }
            .tracking(1.6)
        }
    }
}
