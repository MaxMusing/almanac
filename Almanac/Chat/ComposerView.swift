import AppKit
import SwiftUI

/// Typing, growing and Return-to-send all snap; only the send/stop glyph morphs, and only
/// when it's clicked or the answer finishes.
struct ComposerView: View {
    @EnvironmentObject private var chat: ChatController
    @Environment(\.colorScheme) private var scheme
    var placeholder = "Ask anything"
    @State private var textHeight: CGFloat = 22

    var body: some View {
        ComposerBody(
            composer: chat.composer, chat: chat, generating: chat.isGenerating, scheme: scheme,
            placeholder: placeholder, textHeight: $textHeight)
    }
}

private struct ComposerBody: View {
    @ObservedObject var composer: ComposerModel
    /// Not observed here; `generating` is passed in so the body updates when it flips.
    let chat: ChatController
    let generating: Bool
    let scheme: ColorScheme
    let placeholder: String
    @Binding var textHeight: CGFloat

    private var canSend: Bool {
        !composer.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if composer.draft.isEmpty {
                    Text(placeholder)
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.textTertiary)
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }
                ComposerTextView(
                    text: $composer.draft, height: $textHeight, focusToken: composer.focusToken,
                    onSubmit: {
                        guard !chat.isGenerating else { return }
                        DS.Motion.snap { chat.send() }
                    }
                )
                .frame(height: textHeight)
            }
            .padding(.vertical, 15)
            .padding(.leading, 20)

            sendButton
                .padding(.bottom, 10)
                .padding(.trailing, 10)
        }
        .safeAreaInset(edge: .top, spacing: 0) { ComposerAttachmentBar(composer: composer) }
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.composer, style: .continuous)
                .fill(DS.Color.composer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.composer, style: .continuous)
                .strokeBorder(scheme == .dark ? DS.Color.borderLight : DS.Color.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.045), radius: 4, y: 2)
        .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.035), radius: 20, y: 6)
        .contentShape(Rectangle())
        .onTapGesture { composer.focusToken += 1 }
    }

    /// One circle that stays put; the arrow and the stop square blend into each other.
    private var sendButton: some View {
        let active = generating || canSend
        return Button {
            if generating { chat.stop() } else { chat.send() }
        } label: {
            ZStack {
                if generating {
                    Icon(.stop, size: DS.IconSize.m, weight: .fill)
                        .transition(.morph)
                } else {
                    Icon(.arrowUp, size: DS.IconSize.m, weight: .bold)
                        .transition(.morph)
                }
            }
            .foregroundStyle(active ? DS.Color.onInk : DS.Color.onInkDisabled)
            .frame(width: 32, height: 32)
            .background(Circle().fill(active ? DS.Color.ink : DS.Color.inkDisabled))
            .contentShape(Circle())
            .animation(DS.Motion.morph, value: generating)
        }
        .buttonStyle(PressableButtonStyle(scale: DS.Motion.iconPressScale))
        .disabled(!active)
        .help(generating ? "Stop" : "Send")
        .accessibilityLabel(generating ? "Stop answering" : "Send")
        .tourAnchor("composer-send")
    }
}

/// Growing NSTextView: Return sends, Shift- or Option-Return inserts a newline.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var focusToken: Int
    var onSubmit: () -> Void
    /// Esc. Without it, Esc does what it normally does in a text view.
    var onCancel: (() -> Void)? = nil
    var minHeight: CGFloat = 22
    var maxHeight: CGFloat = 220
    /// What VoiceOver calls the field.
    var accessibilityLabel = "Ask anything"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay

        let tv = SubmitTextView()
        tv.delegate = context.coordinator
        tv.onSubmit = { context.coordinator.parent.onSubmit() }
        tv.onCancel = onCancel
        tv.isRichText = false
        tv.setAccessibilityLabel(accessibilityLabel)
        tv.allowsUndo = true
        tv.font = .systemFont(ofSize: 15)
        tv.textColor = .labelColor
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        tv.defaultParagraphStyle = paragraph
        tv.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        tv.string = text
        tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        scroll.documentView = tv
        context.coordinator.textView = tv
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            context.coordinator.recalculateHeight(deferred: true)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        (tv as? SubmitTextView)?.onCancel = onCancel
        if tv.string != text {
            tv.string = text
            tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            context.coordinator.recalculateHeight(deferred: true)
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: NSTextView?
        var lastFocusToken: Int

        init(_ parent: ComposerTextView) {
            self.parent = parent
            self.lastFocusToken = parent.focusToken
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            parent.text = tv.string
            recalculateHeight(deferred: false)
        }

        /// Typing resizes in the same pass as the text change, so a new line is never clipped
        /// for a frame. Calls from inside a SwiftUI update must defer.
        func recalculateHeight(deferred: Bool) {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height
            let h = min(max(ceil(used), parent.minHeight), parent.maxHeight)
            guard abs(h - parent.height) > 0.5 else { return }
            let binding = parent.$height
            if deferred {
                DispatchQueue.main.async { binding.wrappedValue = h }
            } else {
                binding.wrappedValue = h
            }
        }
    }
}

final class SubmitTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if let onCancel {
            onCancel()
        } else {
            // NSTextView doesn't implement cancelOperation(_:), so super would throw.
            nextResponder?.doCommand(by: #selector(cancelOperation(_:)))
        }
    }

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if isReturn, !hasMarkedText() {
            if modifiers.isEmpty {
                onSubmit?()
                return
            }
            if modifiers == .shift || modifiers == .option {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
        }
        super.keyDown(with: event)
    }
}
