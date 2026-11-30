import AppKit
import SwiftUI

/// Motion tokens and helpers. Every animation in Almanac goes through these; the
/// per-interaction decisions are in almanac-notes/ui-pass/MOTION.md.
extension DS {
    enum Motion {
        enum Duration {
            static let press = 0.10
            static let hover = 0.12
            static let reveal = 0.15
            static let morph = 0.16
            static let disclose = 0.22
            static let enter = 0.24
            static let page = 0.30
        }

        /// cubic-bezier(0.23, 1, 0.32, 1): entering, exiting, hover and press.
        static func out(_ duration: Double) -> Animation {
            .timingCurve(0.23, 1, 0.32, 1, duration: duration * slowdown)
        }

        /// cubic-bezier(0.77, 0, 0.175, 1): only for something already on screen moving or morphing.
        static func inOut(_ duration: Double) -> Animation {
            .timingCurve(0.77, 0, 0.175, 1, duration: duration * slowdown)
        }

        /// No bounce, so reversing mid-flight retargets with the current velocity.
        static func spring(_ duration: Double) -> Animation {
            .spring(duration: duration * slowdown, bounce: 0)
        }

        static var press: Animation { out(Duration.press) }
        static var hover: Animation { out(Duration.hover) }
        static var reveal: Animation { out(Duration.reveal) }
        static var morph: Animation { out(Duration.morph) }
        static var disclose: Animation { out(Duration.disclose) }
        static var enter: Animation { out(Duration.enter) }
        static var page: Animation { spring(Duration.page) }
        static var progress: Animation { out(0.25) }

        static var spin: Animation { .linear(duration: 0.75 * slowdown).repeatForever(autoreverses: false) }
        static var shimmer: Animation { .linear(duration: 1.0 * slowdown).repeatForever(autoreverses: false) }
        static var pulse: Animation { .easeInOut(duration: 0.5 * slowdown).repeatForever(autoreverses: true) }

        static let pressScale: CGFloat = 0.97
        static let cardPressScale: CGFloat = 0.985
        static let iconPressScale: CGFloat = 0.92
        static let enterScale: CGFloat = 0.95
        static let morphBlur: CGFloat = 2
        static let nudge: CGFloat = 6

        /// Debug only: `--slow-motion 4` plays every animation four times slower for review.
        static let slowdown: Double = {
            #if DEBUG
                let args = ProcessInfo.processInfo.arguments
                if let i = args.firstIndex(of: "--slow-motion"), args.indices.contains(i + 1),
                    let factor = Double(args[i + 1]), factor > 0
                {
                    return factor
                }
            #endif
            return 1
        }()

        /// Debug only: `--reduce-motion` behaves as if Reduce Motion were on.
        static let forceReduced: Bool = {
            #if DEBUG
                return ProcessInfo.processInfo.arguments.contains("--reduce-motion")
            #else
                return false
            #endif
        }()

        /// Animates when clicked, snaps when a key triggered it: shortcuts must feel instant.
        @MainActor static func perform(_ animation: Animation, _ body: () -> Void) {
            if NSApp.currentEvent?.type == .keyDown {
                snap(body)
            } else {
                withAnimation(animation, body)
            }
        }

        /// Applies the changes in one frame, overriding implicit `.animation` modifiers on the way.
        @MainActor static func snap(_ body: () -> Void) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, body)
        }
    }
}

// MARK: - Transitions

private struct MorphModifier: ViewModifier {
    var active: Bool
    @Environment(\.motionReduced) private var reduced
    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .blur(radius: active && !reduced ? DS.Motion.morphBlur : 0)
            .scaleEffect(active && !reduced ? DS.Motion.enterScale : 1)
    }
}

extension AnyTransition {
    /// Two states of one element blending into one: opacity, a 2 pt blur and 0.95 scale.
    /// Only the fade under Reduce Motion.
    static var morph: AnyTransition {
        .modifier(active: MorphModifier(active: true), identity: MorphModifier(active: false))
    }

    /// Fade plus a short slide; only the fade under Reduce Motion.
    static func nudge(x: CGFloat = 0, y: CGFloat = 0, reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .opacity.combined(with: .offset(x: x, y: y))
    }
}

// MARK: - Environment

private struct MotionReducedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Reduce Motion is on: drop spatial travel, keep fades.
    var motionReduced: Bool {
        get { self[MotionReducedKey.self] }
        set { self[MotionReducedKey.self] = newValue }
    }
}

/// Publishes the system Reduce Motion setting (or `--reduce-motion` in Debug) as `\.motionReduced`.
struct MotionEnvironment: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    func body(content: Content) -> some View {
        content.environment(\.motionReduced, systemReduced || DS.Motion.forceReduced)
    }
}

// MARK: - Hover, press, timers

private struct PointerHover: ViewModifier {
    @Binding var hovering: Bool
    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                if hovering { hovering = false }
            }
    }
}

extension View {
    /// Pointer-only hover that never sticks: it clears when the view goes away or Almanac goes inactive.
    func pointerHover(_ hovering: Binding<Bool>) -> some View {
        modifier(PointerHover(hovering: hovering))
    }
}

/// Plain button that dips while pressed, for immediate tactile confirmation.
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = DS.Motion.pressScale
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(DS.Motion.press, value: configuration.isPressed)
    }
}

/// Time that only passes while Almanac is frontmost, so confirmations don't expire unseen.
@MainActor
enum ActiveClock {
    static func sleep(_ seconds: Double) async throws {
        var left = seconds
        while left > 0 {
            try await Task.sleep(for: .milliseconds(100))
            if NSApp.isActive { left -= 0.1 }
        }
    }
}
