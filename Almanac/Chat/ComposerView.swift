import AppKit
import SwiftUI

struct ComposerView: View {
    @EnvironmentObject private var chat: ChatController
    @Environment(\.colorScheme) private var scheme
    var placeholder = "Ask anything"
    @State private var textHeight: CGFloat = 22

    private var canSend: Bool {
        !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if chat.draft.isEmpty {
                    Text(placeholder)
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Color.textTertiary)
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }
                ComposerTextView(
                    text: $chat.draft, height: $textHeight, focusToken: chat.composerFocusToken,
                    onSubmit: { if !chat.isGenerating { chat.send() } }
                )
                .frame(height: textHeight)
            }
            .padding(.vertical, 15)
            .padding(.leading, 20)

            sendButton
                .padding(.bottom, 10)
                .padding(.trailing, 10)
        }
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
        .animation(DS.Motion.spring, value: textHeight)
        .contentShape(Rectangle())
        .onTapGesture { chat.composerFocusToken += 1 }
    }

    @ViewBuilder private var sendButton: some View {
        if chat.isGenerating {
            Button { chat.stop() } label: {
                Image(systemName: "square.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(DS.Color.onInk)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(DS.Color.ink))
            }
            .buttonStyle(.plain)
            .help("Stop")
            .keyboardShortcut(".", modifiers: .command)
            .transition(.scale.combined(with: .opacity))
        } else {
            Button { chat.send() } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(canSend ? DS.Color.onInk : DS.Color.onInkDisabled)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(canSend ? DS.Color.ink : DS.Color.inkDisabled))
                    .animation(DS.Motion.hover, value: canSend)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Send")
            .tourAnchor("composer-send")
            .transition(.scale.combined(with: .opacity))
        }
    }
}

/// Growing NSTextView: Return sends, Shift- or Option-Return inserts a newline.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var focusToken: Int
    var onSubmit: () -> Void
    var minHeight: CGFloat = 22
    var maxHeight: CGFloat = 220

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
        tv.isRichText = false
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
        scroll.documentView = tv
        context.coordinator.textView = tv
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            context.coordinator.recalculateHeight()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        if tv.string != text {
            tv.string = text
            tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            context.coordinator.recalculateHeight()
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
            recalculateHeight()
        }

        func recalculateHeight() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height
            let h = min(max(ceil(used), parent.minHeight), parent.maxHeight)
            if abs(h - parent.height) > 0.5 {
                let binding = parent.$height
                DispatchQueue.main.async { binding.wrappedValue = h }
            }
        }
    }
}

final class SubmitTextView: NSTextView {
    var onSubmit: (() -> Void)?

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
