import SwiftUI

struct UserMessageView: View {
    @EnvironmentObject private var chat: ChatController
    let message: ChatMessage
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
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
            HStack(spacing: 2) {
                IconButton(systemName: "doc.on.doc", help: "Copy", size: 26, symbolSize: 12) {
                    chat.copy(message)
                }
            }
            .opacity(hovering ? 1 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 64)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(DS.Motion.hover, value: hovering)
    }
}

struct AssistantMessageView: View {
    @EnvironmentObject private var chat: ChatController
    let message: ChatMessage
    let isLast: Bool
    @State private var hovering = false
    @State private var showThinking = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let thinking = message.thinking, !thinking.isEmpty {
                thinkingDisclosure(thinking)
            }
            if message.content.isEmpty && message.isStreaming {
                StreamingStatusView(text: chat.statusLine)
            } else {
                MarkdownView(text: message.content)
            }
            if !message.citations.isEmpty && !(message.isStreaming && message.content.isEmpty) {
                CitationChips(citations: message.citations) { chat.openCitation($0) }
                    .padding(.top, 2)
                    .transition(.opacity)
            }
            if !message.isStreaming {
                actions
                    .opacity(isLast || hovering ? 1 : 0)
                    .padding(.leading, -6)
                    .padding(.top, -4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(DS.Motion.hover, value: hovering)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            IconButton(
                systemName: copied ? "checkmark" : "doc.on.doc", help: "Copy", size: 28, symbolSize: 13
            ) {
                chat.copy(message)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }
            if isLast {
                IconButton(systemName: "arrow.clockwise", help: "Regenerate", size: 28, symbolSize: 13) {
                    chat.regenerate()
                }
            }
        }
    }

    private func thinkingDisclosure(_ thinking: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(DS.Motion.spring) { showThinking.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(thinkingLabel)
                        .font(DS.Font.ui)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showThinking ? 90 : 0))
                }
                .foregroundStyle(DS.Color.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .shimmer(message.isStreaming && message.content.isEmpty)

            if showThinking {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 1).fill(DS.Color.border).frame(width: 2)
                    Text(thinking.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(DS.Font.ui)
                        .lineSpacing(3)
                        .foregroundStyle(DS.Color.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var thinkingLabel: String {
        if let d = message.thinkingDuration, !(message.isStreaming && message.content.isEmpty) {
            return "Thought for \(max(1, Int(d.rounded())))s"
        }
        return "Thinking"
    }
}

struct StreamingStatusView: View {
    let text: String?
    var body: some View {
        if let text, text != "Thinking" {
            HStack(spacing: 8) {
                Image(systemName: text.hasPrefix("Search") ? "magnifyingglass" : (text.hasPrefix("Read") ? "book" : "pencil.line"))
                    .font(.system(size: 13))
                Text(text + "…")
                    .font(DS.Font.callout)
                    .lineLimit(1)
            }
            .foregroundStyle(DS.Color.textSecondary)
            .shimmer()
            .frame(height: 22)
            .transition(.opacity)
        } else {
            PulsingDot()
                .frame(height: 22)
                .transition(.opacity)
        }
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
            .background(Capsule().fill(hovering ? DS.Color.hover : DS.Color.surface))
            .overlay(Capsule().strokeBorder(DS.Color.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .tourAnchor("citation-\(citation.index)")
        .help("Open “\(citation.title)”")
        .onHover { hovering = $0 }
        .animation(DS.Motion.hover, value: hovering)
    }
}

struct GenerationErrorView: View {
    let message: String
    var retry: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 16))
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
