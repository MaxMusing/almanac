import SwiftUI

struct ConversationView: View {
    @EnvironmentObject private var chat: ChatController

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if chat.messages.isEmpty {
                            emptyState
                                .padding(.top, 80)
                        }
                        ForEach(chat.messages) { message in
                            MessageBubble(message: message)
                                .id(message.id)
                        }
                        if let status = chat.statusLine {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                                .id("status")
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: chat.messages.last?.content) { _, _ in
                    if let last = chat.messages.last?.id {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
            }

            ComposerView()
                .padding(.horizontal, 28)
                .padding(.bottom, 18)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("Almanac")
                .font(.system(size: 36, weight: .semibold, design: .serif))
            Text("Ask anything, no internet needed.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct ComposerView: View {
    @EnvironmentObject private var chat: ChatController
    @Environment(\.almanacScreenshotting) private var screenshotting
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if screenshotting {
                Text(chat.draft.isEmpty ? "Ask anything" : chat.draft)
                    .foregroundStyle(chat.draft.isEmpty ? .tertiary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("Ask anything", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit {
                        if NSEvent.modifierFlags.contains(.shift) { return }
                        chat.send()
                    }
            }

            if chat.isGenerating {
                Button { chat.stop() } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
            } else {
                Button { chat.send() } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: AlmanacTheme.composerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: AlmanacTheme.composerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                )
        )
        .onAppear {
            if !screenshotting { focused = true }
        }
    }
}

struct MessageBubble: View {
    @EnvironmentObject private var chat: ChatController
    let message: ChatMessage

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 8) {
            if message.role == .user {
                Text(message.content)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                    .frame(maxWidth: 520, alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let thinking = message.thinking, !thinking.isEmpty {
                        DisclosureGroup(
                            message.thinkingDuration.map { String(format: "Thought for %.0fs", $0) }
                                ?? "Thinking"
                        ) {
                            Text(thinking)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    MarkdownView(text: message.content)
                    if !message.citations.isEmpty {
                        FlowCitations(citations: message.citations) { c in
                            chat.openCitation(c)
                        }
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
            }
        }
    }
}

struct FlowCitations: View {
    let citations: [Citation]
    var onTap: (Citation) -> Void

    var body: some View {
        FlexibleChipWrap(citations) { c in
            Button {
                onTap(c)
            } label: {
                Text("\(c.index)  \(c.title)")
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
    }
}

/// Simple wrapping layout for chips
struct FlexibleChipWrap<Data: RandomAccessCollection, Content: View>: View
where Data.Element: Identifiable {
    let data: Data
    let content: (Data.Element) -> Content

    init(_ data: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) {
        self.data = data
        self.content = content
    }

    var body: some View {
        // Approximate wrap with LazyVGrid
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)],
            alignment: .leading,
            spacing: 6
        ) {
            ForEach(Array(data), id: \.id) { item in
                content(item)
            }
        }
    }
}

struct MarkdownView: View {
    let text: String
    var body: some View {
        // Attributed markdown (macOS 14+)
        Text(LocalizedStringKey(text))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(nil, value: text.count)
    }
}
