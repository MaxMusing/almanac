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
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.35)
            .contentShape(Capsule(style: .continuous))
            .scaleEffect(configuration.isPressed ? DS.Motion.pressScale : 1)
            .animation(DS.Motion.press, value: configuration.isPressed)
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
                .contentShape(Capsule(style: .continuous))
                .opacity(isEnabled ? 1 : 0.4)
                .pointerHover($hovering)
                .animation(DS.Motion.hover, value: hovering)
                .scaleEffect(configuration.isPressed ? DS.Motion.pressScale : 1)
                .animation(DS.Motion.press, value: configuration.isPressed)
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
                .contentShape(Capsule(style: .continuous))
                .pointerHover($hovering)
                .animation(DS.Motion.hover, value: hovering)
                .scaleEffect(configuration.isPressed ? DS.Motion.pressScale : 1)
                .animation(DS.Motion.press, value: configuration.isPressed)
        }
    }
}

/// Square icon button with a hover fill, as in ChatGPT's toolbar and message actions.
struct IconButton: View {
    let icon: Icon.Name
    var help: String
    var size: CGFloat = 28
    var iconSize: CGFloat = DS.IconSize.m
    var tint: Color = DS.Color.textSecondary
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                // Icon swaps (copy → check) blend into one another.
                Icon(icon, size: iconSize)
                    .id(icon)
                    .transition(.morph)
            }
            .foregroundStyle(hovering ? DS.Color.textPrimary : tint)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
                    .fill(hovering ? DS.Color.hover : .clear)
            )
            .contentShape(Rectangle())
            .animation(DS.Motion.hover, value: hovering)
            .animation(DS.Motion.morph, value: icon)
        }
        .buttonStyle(PressableButtonStyle(scale: DS.Motion.iconPressScale))
        .help(help)
        .pointerHover($hovering)
        .accessibilityLabel(Self.spoken(help))
    }

    /// The tooltip without its shortcut: "Previous (⇧⌘G)" is read as "Previous".
    nonisolated static func spoken(_ help: String) -> String {
        guard help.hasSuffix(")"), let open = help.range(of: " (", options: .backwards) else { return help }
        return String(help[..<open.lowerBound])
    }
}

// MARK: - Rows & surfaces

/// A row with ChatGPT-style hover and selected fills. Fills snap: rows are swept past
/// constantly, and a fade would trail behind the pointer.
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
            .pointerHover($hovering)
    }
}

/// List-row button: hover and pressed fills snap, like native Mac lists.
struct RowButtonStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = DS.Radius.row

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, selected: selected, radius: radius)
    }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let radius: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(
                            selected || configuration.isPressed
                                ? DS.Color.selected : (hovering ? DS.Color.hover : .clear))
                )
                .pointerHover($hovering)
        }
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

/// "Show more" under a suggested choice: reveals the rest of the list in place.
struct DisclosureButton: View {
    let title: String
    var expandedTitle = "Fewer options"
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        Button {
            DS.Motion.perform(DS.Motion.disclose, action)
        } label: {
            HStack(spacing: 4) {
                Text(expanded ? expandedTitle : title)
                Icon(.caretDown, size: DS.IconSize.xs, weight: .bold)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .animation(DS.Motion.inOut(DS.Motion.Duration.disclose), value: expanded)
            }
        }
        .buttonStyle(GhostButtonStyle())
    }
}

/// A plain search field for filtering a long list in place.
struct FilterField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Icon(.magnifyingGlass, size: DS.IconSize.s)
                .foregroundStyle(DS.Color.textTertiary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .font(DS.Font.callout)
            if !text.isEmpty {
                IconButton(icon: .xCircle, help: "Clear", size: 22, iconSize: DS.IconSize.s) { text = "" }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Color.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Color.border, lineWidth: 1))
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

struct ThinProgressBar: View {
    var value: Double
    var height: CGFloat = 4
    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let fraction = max(min(max(value, 0), 1), width > 0 ? height / width : 0)
            Capsule(style: .continuous)
                .fill(DS.Color.border)
                .overlay(alignment: .leading) {
                    // A full-width fill slid into place: progress animates an offset, not a frame.
                    Capsule(style: .continuous)
                        .fill(DS.Color.ink)
                        .frame(width: width)
                        .offset(x: -width * (1 - fraction))
                        .animation(DS.Motion.progress, value: value)
                }
                .clipShape(Capsule(style: .continuous))
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((min(max(value, 0), 1) * 100).rounded())) percent")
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
        .animation(DS.Motion.progress, value: value)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((min(max(value, 0), 1) * 100).rounded())) percent")
    }
}

/// Indeterminate spinner. It turns faster than the system one: a quick loader makes the wait feel shorter.
/// The angle comes from the clock each frame, so only the rotation ever moves.
struct Spinner: View {
    var size: CGFloat = 13

    var body: some View {
        TimelineView(.animation) { context in
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(DS.Color.textSecondary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .rotationEffect(.degrees(DS.Motion.Loop.ramp(context.date, period: DS.Motion.Loop.spin) * 360))
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("Loading")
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
            .background(Capsule(style: .continuous).fill(DS.Color.bubble))
    }
}

/// Moving highlight across text for in-progress labels ("Searching Wikipedia…").
/// Under Reduce Motion the sweep becomes a gentle opacity pulse.
struct Shimmer: ViewModifier {
    @Environment(\.motionReduced) private var reduced

    func body(content: Content) -> some View {
        TimelineView(.animation) { context in
            if reduced {
                content
                    .opacity(1 - 0.45 * DS.Motion.Loop.pulse(context.date, half: DS.Motion.Loop.pulseHalf))
            } else {
                let sweep = DS.Motion.Loop.ramp(context.date, period: DS.Motion.Loop.shimmer) * 2 - 1
                content.overlay(
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [.clear, DS.Color.surface.opacity(0.85), .clear],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 0.6)
                        .offset(x: sweep * geo.size.width * 1.4)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                )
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
    @Environment(\.motionReduced) private var reduced
    var body: some View {
        TimelineView(.animation) { context in
            let on = DS.Motion.Loop.pulse(context.date, half: DS.Motion.Loop.pulseHalf)
            Circle()
                .fill(DS.Color.ink)
                .scaleEffect(reduced ? 1 : 0.75 + 0.25 * on)
                .opacity(0.45 + 0.55 * on)
        }
        .frame(width: 10, height: 10)
        .accessibilityElement()
        .accessibilityLabel("Thinking")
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
        .accessibilityHidden(true)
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
    /// Decimal (Finder-style) units with exactly one decimal, so "13.0 GB" never turns into "13 GB".
    private static let units = ["KB", "MB", "GB", "TB"]

    static func bytes(_ bytes: Int64) -> String {
        let unit = unitIndex(for: bytes)
        return "\(number(bytes, unit: unit)) \(units[unit])"
    }

    /// "1.4 GB of 13.0 GB": both sides in the total's unit, so the text keeps its width as it counts up.
    static func progress(_ done: Int64, of total: Int64) -> String {
        let unit = unitIndex(for: max(done, total))
        return "\(number(done, unit: unit)) \(units[unit]) of \(number(total, unit: unit)) \(units[unit])"
    }

    private static func unitIndex(for bytes: Int64) -> Int {
        var value = Double(abs(bytes)) / 1000
        var unit = 0
        // 999.95 would round up to "1000.0", so it moves to the next unit instead.
        while value >= 999.95, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return unit
    }

    private static func number(_ bytes: Int64, unit: Int) -> String {
        let value = Double(bytes) / pow(1000, Double(unit + 1))
        return value.formatted(.number.precision(.fractionLength(1)))
    }
}
