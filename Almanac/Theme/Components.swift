import AppKit
import SwiftUI

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 36
    var fullWidth = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(height >= 44 ? DS.Font.calloutMedium : DS.Font.uiMedium)
            .foregroundStyle(DS.Color.onInk)
            .padding(.horizontal, height >= 44 ? 22 : 16)
            .frame(height: height)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(Capsule(style: .continuous).fill(DS.Color.ink))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
            .contentShape(Capsule())
            .animation(DS.Motion.hover, value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 30
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        SecondaryButtonBody(configuration: configuration, height: height, fullWidth: fullWidth)
    }

    private struct SecondaryButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let height: CGFloat
        let fullWidth: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(DS.Font.uiMedium)
                .foregroundStyle(DS.Color.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: height)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(
                    Capsule(style: .continuous)
                        .fill(hovering || configuration.isPressed ? DS.Color.hover : .clear)
                )
                .overlay(Capsule(style: .continuous).strokeBorder(DS.Color.border, lineWidth: 1))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
                .animation(DS.Motion.hover, value: hovering)
        }
    }
}

/// Text-only button that picks up a soft fill on hover (Back, Show more, etc.).
struct GhostButtonStyle: ButtonStyle {
    var height: CGFloat = 30
    var foreground: Color = DS.Color.textSecondary

    func makeBody(configuration: Configuration) -> some View {
        GhostBody(configuration: configuration, height: height, foreground: foreground)
    }

    private struct GhostBody: View {
        let configuration: ButtonStyleConfiguration
        let height: CGFloat
        let foreground: Color
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(DS.Font.uiMedium)
                .foregroundStyle(hovering ? DS.Color.textPrimary : foreground)
                .padding(.horizontal, 12)
                .frame(height: height)
                .background(
                    Capsule(style: .continuous)
                        .fill(hovering || configuration.isPressed ? DS.Color.hover : .clear)
                )
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(DS.Motion.hover, value: hovering)
        }
    }
}

/// Square icon button with a hover fill, as in ChatGPT's toolbar and message actions.
struct IconButton: View {
    let systemName: String
    var help: String
    var size: CGFloat = 28
    var symbolSize: CGFloat = 14
    var tint: Color = DS.Color.textSecondary
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: symbolSize, weight: .regular))
                .foregroundStyle(hovering ? DS.Color.textPrimary : tint)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
                        .fill(hovering ? DS.Color.hover : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
        .animation(DS.Motion.hover, value: hovering)
        .accessibilityLabel(help)
    }
}

// MARK: - Rows & surfaces

/// A row with ChatGPT-style hover and selected fills.
struct HoverRowBackground: ViewModifier {
    var selected: Bool
    var radius: CGFloat = DS.Radius.row
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(selected ? DS.Color.selected : (hovering ? DS.Color.hover : .clear))
            )
            .onHover { hovering = $0 }
            .animation(DS.Motion.hover, value: hovering)
    }
}

extension View {
    func hoverRow(selected: Bool = false, radius: CGFloat = DS.Radius.row) -> some View {
        modifier(HoverRowBackground(selected: selected, radius: radius))
    }

    /// Grouped settings-style container.
    func cardSurface(radius: CGFloat = DS.Radius.card) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(DS.Color.surfaceSecondary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(DS.Color.borderLight, lineWidth: 1)
        )
    }
}

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title)
            .font(DS.Font.captionMedium)
            .foregroundStyle(DS.Color.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(DS.Color.borderLight).frame(height: 1)
    }
}

// MARK: - Indicators

struct StatusDot: View {
    enum Tone { case success, warning, danger, neutral }
    var tone: Tone
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
    }
    private var color: Color {
        switch tone {
        case .success: DS.Color.success
        case .warning: DS.Color.warning
        case .danger: DS.Color.danger
        case .neutral: DS.Color.textTertiary
        }
    }
}

struct ThinProgressBar: View {
    var value: Double
    var height: CGFloat = 4
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Color.border)
                Capsule()
                    .fill(DS.Color.ink)
                    .frame(width: max(height, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.3), value: value)
    }
}

/// Small circular progress for inline download states.
struct ProgressRing: View {
    var value: Double
    var size: CGFloat = 16
    var body: some View {
        ZStack {
            Circle().stroke(DS.Color.border, lineWidth: 2)
            Circle()
                .trim(from: 0, to: max(0.02, min(value, 1)))
                .stroke(DS.Color.ink, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.3), value: value)
    }
}

struct Badge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(DS.Color.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(DS.Color.bubble))
    }
}

/// Moving highlight across text for in-progress labels ("Searching Wikipedia…").
struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, DS.Color.surface.opacity(0.85), .clear],
                        startPoint: .leading, endPoint: .trailing
                    )
                    .frame(width: geo.size.width * 0.6)
                    .offset(x: phase * geo.size.width * 1.4)
                    .blendMode(.normal)
                }
                .mask(content)
                .allowsHitTesting(false)
            )
            .onAppear {
                withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }
}

extension View {
    func shimmer(_ active: Bool = true) -> some View {
        Group {
            if active { modifier(Shimmer()) } else { self }
        }
    }
}

/// Pulsing dot shown while waiting for the first token.
struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle()
            .fill(DS.Color.ink)
            .frame(width: 10, height: 10)
            .scaleEffect(on ? 1 : 0.6)
            .opacity(on ? 1 : 0.5)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    on = true
                }
            }
    }
}

/// Almanac's mark: a cloth-bound book with an embossed A.
struct AlmanacMark: View {
    var size: CGFloat = 56
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.80, green: 0.42, blue: 0.29), Color(red: 0.69, green: 0.33, blue: 0.22)],
                        startPoint: .top, endPoint: .bottom)
                )
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            Rectangle()
                .fill(Color.black.opacity(0.12))
                .frame(width: size * 0.07)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, size * 0.16)
            Text("A")
                .font(.system(size: size * 0.5, weight: .semibold, design: .serif))
                .foregroundStyle(Color(red: 0.98, green: 0.93, blue: 0.86))
                .shadow(color: .black.opacity(0.25), radius: 0, x: 0, y: 1)
                .offset(x: size * 0.04)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
    }
}

/// Keyboard shortcut hint, e.g. "⌘K".
struct KeyHint: View {
    let keys: String
    var body: some View {
        Text(keys)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(DS.Color.textTertiary)
    }
}

enum Format {
    static func bytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
