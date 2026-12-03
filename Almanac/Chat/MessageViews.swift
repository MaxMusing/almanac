import SwiftUI

/// What a message row can do. Rows take closures instead of observing `ChatController`, so
/// they re-render only when their own message changes.
struct MessageActions {
    var copy: (ChatMessage) -> Void
    var regenerate: () -> Void
    var openCitation: (Citation) -> Void
    /// Replaces a question's text, drops everything after it, and answers again.
    var edit: (ChatMessage, String) -> Void = { _, _ in }
    /// Opens the inline editor for a question, or closes it with nil.
    var setEditing: (String?) -> Void = { _ in }
    /// Opens Settings › Memory.
    var openMemory: () -> Void = {}
    /// Shows a question's photo large.
    var openImage: (MessageImage) -> Void = { _ in }
}

struct UserMessageView: View, Equatable {
    let message: ChatMessage
    let copied: Bool
    /// Off while an answer is being written.
    let canEdit: Bool
    let editing: Bool
    let actions: MessageActions
    @State private var hovering = false

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.message == b.message && a.copied == b.copied && a.canEdit == b.canEdit && a.editing == b.editing
    }

    var body: some View {
        if editing {
            MessageEditor(
                text: message.content,
                onCancel: { DS.Motion.snap { actions.setEditing(nil) } },
                onSubmit: { text in DS.Motion.snap { actions.edit(message, text) } })
        } else {
            bubble
        }
    }

    private var bubble: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let article = message.citations.first {
                let source = LibraryService.shared.citationSource(archiveID: article.archiveID)
                ArticleChip(
                    title: article.title, subtitle: source.label, spokenSubtitle: source.spokenLabel(),
                    onOpen: { actions.openCitation(article) })
            }
            if !message.images.isEmpty {
                MessageImageStrip(images: message.images, onOpen: actions.openImage)
            }
            // A photo sent on its own has no text bubble.
            if !message.content.isEmpty {
                Text(message.content)
                    .font(DS.Font.body)
                    .lineSpacing(4)
                    .foregroundStyle(DS.Color.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.bubble, style: .continuous)
                            .fill(DS.Color.bubble)
                    )
                    .frame(maxWidth: 560, alignment: .trailing)
            }
            HStack(spacing: 0) {
                IconButton(icon: copied ? .check : .copy, help: "Copy", size: 28, iconSize: DS.IconSize.m) {
                    actions.copy(message)
                }
                if canEdit {
                    IconButton(icon: .pencil, help: "Edit message", size: 28, iconSize: DS.IconSize.m) {
                        DS.Motion.snap { actions.setEditing(message.id) }
                    }
                    .tourAnchor("edit-\(message.id)")
                }
            }
            .padding(.trailing, -6)
            .opacity(hovering || copied ? 1 : 0)
            .animation(DS.Motion.reveal, value: hovering)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 64)
        .contentShape(Rectangle())
        .pointerHover($hovering)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("You")
    }
}

/// Inline editor for a sent question, shaped like the composer: Return or Send submits, Esc or
/// Cancel puts the question back as it was.
private struct MessageEditor: View {
    @State var text: String
    let onCancel: () -> Void
    let onSubmit: (String) -> Void
    @State private var height: CGFloat = 22

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            ComposerTextView(
                text: $text, height: $height, focusToken: 0, onSubmit: submit, onCancel: onCancel,
                maxHeight: 320, accessibilityLabel: "Edit your question"
            )
            .frame(height: height)
            .padding(.horizontal, 6)
            .padding(.top, 5)
            HStack(spacing: 8) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(SecondaryButtonStyle(height: 32))
                Button("Send", action: submit)
                    .buttonStyle(PrimaryButtonStyle(height: 32))
                    .disabled(trimmed.isEmpty)
            }
        }
        // The buttons are 32 pt capsules 10 pt in, so the card's corners are concentric with them.
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.composer, style: .continuous)
                .fill(DS.Color.bubble)
        )
        .frame(maxWidth: .infinity)
        .padding(.leading, 64)
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        onSubmit(trimmed)
    }
}

/// An answer. While it streams, `live` is the controller's `LiveAnswer` and the text comes
/// from there; afterwards it's `LiveAnswer.idle`, so the row keeps its identity and the
/// chips and actions can fade in when the answer completes.
struct AssistantMessageView: View, Equatable {
    let message: ChatMessage
    let isLast: Bool
    let copied: Bool
    @ObservedObject var live: LiveAnswer
    let actions: MessageActions
    @Environment(\.motionReduced) private var reduced
    @State private var hovering = false
    @State private var showThinking = false

    /// `live` and `actions` are left out: `live` only swaps when `message.isStreaming` flips,
    /// and the action closures are rebuilt every render without changing behaviour.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.message == b.message && a.isLast == b.isLast && a.copied == b.copied
    }

    private var shown: ChatMessage {
        if let streaming = live.message, streaming.id == message.id { return streaming }
        return message
    }

    var body: some View {
        let shown = shown
        VStack(alignment: .leading, spacing: 12) {
            if let thinking = shown.thinking, !thinking.isEmpty {
                thinkingDisclosure(thinking, message: shown)
            }
            if let note = shown.memoryNote {
                MemoryNoteView(text: note, action: actions.openMemory)
            }
            if shown.content.isEmpty && shown.isStreaming {
                StreamingStatusView(text: live.statusLine)
            } else {
                MarkdownView(text: shown.content)
            }
            if !shown.isStreaming {
                Group {
                    if !shown.citations.isEmpty {
                        CitationChips(citations: shown.citations, onTap: actions.openCitation)
                            .padding(.top, 2)
                    }
                    actions(for: shown)
                        .opacity(isLast || hovering || copied ? 1 : 0)
                        .animation(DS.Motion.reveal, value: hovering)
                        .padding(.leading, -6)
                        .padding(.top, -4)
                }
                .transition(.opacity)
            }
        }
        .animation(DS.Motion.enter, value: shown.isStreaming)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .pointerHover($hovering)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Almanac")
    }

    private func actions(for message: ChatMessage) -> some View {
        HStack(spacing: 0) {
            IconButton(icon: copied ? .check : .copy, help: "Copy", size: 28, iconSize: DS.IconSize.m) {
                actions.copy(message)
            }
            if isLast {
                IconButton(icon: .arrowClockwise, help: "Regenerate", size: 28, iconSize: DS.IconSize.m) {
                    actions.regenerate()
                }
            }
        }
    }

    private func thinkingDisclosure(_ thinking: String, message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                DS.Motion.perform(DS.Motion.disclose) { showThinking.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(thinkingLabel(message))
                        .font(DS.Font.ui)
                    Icon(.caretRight, size: DS.IconSize.xs, weight: .bold)
                        .rotationEffect(.degrees(showThinking ? 90 : 0))
                        .animation(DS.Motion.inOut(DS.Motion.Duration.disclose), value: showThinking)
                }
                .foregroundStyle(DS.Color.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showThinking ? "Expanded" : "Collapsed")
            .shimmer(message.isStreaming && message.content.isEmpty)

            if showThinking {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: DS.Radius.bar, style: .continuous)
                        .fill(DS.Color.border).frame(width: 2)
                    Text(thinking.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(DS.Font.ui)
                        .lineSpacing(3)
                        .foregroundStyle(DS.Color.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.nudge(y: -DS.Motion.nudge, reduced: reduced))
            }
        }
    }

    private func thinkingLabel(_ message: ChatMessage) -> String {
        if let d = message.thinkingDuration, !(message.isStreaming && message.content.isEmpty) {
            return "Thought for \(max(1, Int(d.rounded())))s"
        }
        return "Thinking"
    }
}

/// "Saved to memory" above an answer that changed what Almanac remembers; opens Settings › Memory.
struct MemoryNoteView: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Icon(.brain, size: DS.IconSize.s)
                Text(text)
                    .font(DS.Font.ui)
            }
            .foregroundStyle(hovering ? DS.Color.textSecondary : DS.Color.textTertiary)
            .contentShape(Rectangle())
            .animation(DS.Motion.hover, value: hovering)
        }
        .buttonStyle(PressableButtonStyle())
        .help("Open Settings › Memory")
        .pointerHover($hovering)
        .tourAnchor("memory-note")
    }
}

/// "Searching Wikipedia…", "Reading…", "Writing…": each step blends into the next.
struct StreamingStatusView: View {
    let text: String?

    private var label: String? {
        guard let text, text != "Thinking" else { return nil }
        return text
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let label {
                HStack(spacing: 8) {
                    Icon(icon(for: label), size: DS.IconSize.m)
                    Text(label + "…")
                        .font(DS.Font.callout)
                        .lineLimit(1)
                }
                .foregroundStyle(DS.Color.textSecondary)
                .shimmer()
                .id(label)
                .transition(.morph)
            } else {
                PulsingDot()
                    .transition(.morph)
            }
        }
        .frame(height: 22)
        .animation(DS.Motion.morph, value: label)
    }

    private func icon(for label: String) -> Icon.Name {
        if label.hasPrefix("Search") { return .magnifyingGlass }
        if label.hasPrefix("Read") { return .book }
        if label.hasSuffix("memory") { return .brain }
        return .pencil
    }
}

struct CitationChips: View {
    let citations: [Citation]
    var onTap: (Citation) -> Void

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(citations) { c in
                CitationChip(citation: c) { onTap(c) }
            }
        }
    }
}

struct CitationChip: View {
    let citation: Citation
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        // Where it's from stays out of the chip: its tooltip and VoiceOver say, and the reader shows it.
        let source = LibraryService.shared.citationSource(archiveID: citation.archiveID, path: citation.path)
        Button(action: action) {
            HStack(spacing: 6) {
                Text("\(citation.index)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(DS.Color.textSecondary)
                    .frame(width: 17, height: 17)
                    .background(Circle().fill(DS.Color.bubble))
                Text(citation.title)
                    .font(DS.Font.captionMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: 240, alignment: .leading)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .frame(height: 27)
            .background(Capsule(style: .continuous).fill(hovering ? DS.Color.hover : DS.Color.surface))
            .overlay(Capsule(style: .continuous).strokeBorder(DS.Color.border, lineWidth: 1))
            .contentShape(Capsule(style: .continuous))
            .animation(DS.Motion.hover, value: hovering)
        }
        .buttonStyle(PressableButtonStyle())
        .tourAnchor("citation-\(citation.index)")
        .help("Open “\(citation.title)” · \(source.detail())")
        .accessibilityLabel("Citation \(citation.index): \(citation.title)")
        .accessibilityValue(source.spokenLabel())
        .accessibilityHint("Opens the article beside the chat")
        .pointerHover($hovering)
    }
}

struct GenerationErrorView: View {
    let message: String
    var retry: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Icon(.warningCircle, size: DS.IconSize.l, weight: .fill)
                .foregroundStyle(DS.Color.danger)
            VStack(alignment: .leading, spacing: 2) {
                Text("Something went wrong while answering")
                    .font(DS.Font.calloutMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                Text(message)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            Button("Try again", action: retry)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .fill(DS.Color.dangerSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Color.danger.opacity(0.18), lineWidth: 1)
        )
    }
}

/// Wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(widest, maxWidth), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
