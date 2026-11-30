import SwiftUI

struct ConversationView: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var app: AppState

    private var isEmpty: Bool { chat.messages.isEmpty && !chat.isGenerating }

    var body: some View {
        VStack(spacing: 0) {
            if isEmpty {
                Spacer(minLength: 24)
                Text(greeting)
                    .font(DS.Font.display)
                    .tracking(-0.4)
                    .foregroundStyle(DS.Color.textPrimary)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 28)
                    .transition(.opacity)
            } else {
                messageList
                    .transition(.opacity)
            }

            VStack(spacing: 10) {
                ModelStatusPill()
                ComposerView(placeholder: composerPlaceholder)
            }
            .frame(maxWidth: DS.Layout.column)
            .padding(.horizontal, DS.Layout.gutter)

            if isEmpty {
                SuggestionList()
                    .frame(maxWidth: DS.Layout.column)
                    .padding(.horizontal, DS.Layout.gutter + 4)
                    .padding(.top, 18)
                    .transition(.opacity)
                Spacer(minLength: 24)
            } else {
                Text("Almanac can make mistakes. Check important information.")
                    .font(DS.Font.footnote)
                    .foregroundStyle(DS.Color.textTertiary)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.Color.surface)
        .animation(DS.Motion.spring, value: isEmpty)
    }

    private var greeting: String {
        "What would you like to know?"
    }

    private var composerPlaceholder: String {
        switch chat.modelStatus {
        case .ready, .loading: "Ask anything"
        default: app.library.openItems.isEmpty ? "Ask anything" : "Search your Library"
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, message in
                        Group {
                            if message.role == .user {
                                UserMessageView(message: message)
                            } else {
                                AssistantMessageView(
                                    message: message, isLast: index == chat.messages.count - 1)
                            }
                        }
                        .padding(.top, index == 0 ? 0 : spacing(before: message, index: index))
                        .id(message.id)
                    }
                    if let error = chat.generationError, !chat.isGenerating {
                        GenerationErrorView(message: error) { chat.regenerate() }
                            .padding(.top, 16)
                            .id("error")
                    }
                    Color.clear.frame(height: 28).id("bottom")
                }
                .frame(maxWidth: DS.Layout.column)
                .padding(.horizontal, DS.Layout.gutter)
                .padding(.top, 28)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .onAppear { scrollToBottom(proxy) }
            .onChange(of: chat.messages.count) { _, _ in
                withAnimation(DS.Motion.spring) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: chat.messages.last?.content.count ?? 0) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: chat.selectedThreadID) { _, _ in scrollToBottom(proxy) }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func spacing(before message: ChatMessage, index: Int) -> CGFloat {
        let previous = chat.messages[index - 1]
        if message.role == .user { return previous.role == .user ? 8 : 28 }
        return 20
    }
}

/// Quiet line above the composer when the model isn't ready.
struct ModelStatusPill: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var app: AppState

    var body: some View {
        Group {
            switch chat.modelStatus {
            case .loading(let name):
                pill {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                    Text("Loading \(name)…")
                }
            case .downloading(let name, let fraction):
                pill {
                    ProgressRing(value: fraction ?? 0, size: 13)
                    Text(
                        "\(name) is downloading\(fraction.map { " · \(Int($0 * 100))%" } ?? ""). Until it's ready, Almanac searches your Library."
                    )
                }
            case .failed(let name, _):
                pill {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DS.Color.warning)
                    Text("Couldn't load \(name).")
                    Button("Try again") { Task { await app.warmEngine() } }
                        .buttonStyle(.plain)
                        .font(DS.Font.captionMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                        .underline()
                }
            case .none, .ready:
                EmptyView()
            }
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .animation(DS.Motion.spring, value: chat.modelStatus)
    }

    private func pill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(DS.Color.surfaceSecondary))
            .overlay(Capsule().strokeBorder(DS.Color.borderLight, lineWidth: 1))
    }
}

struct SuggestionList: View {
    @EnvironmentObject private var chat: ChatController

    private let suggestions: [(icon: String, text: String)] = [
        ("drop", "How do I make water safe to drink?"),
        ("bandage", "What's the first aid for a burn?"),
        ("moon.stars", "Why does the Moon have phases?"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(suggestions, id: \.text) { s in
                Button {
                    chat.send(s.text)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: s.icon)
                            .font(.system(size: 14))
                            .frame(width: 18)
                            .foregroundStyle(DS.Color.textTertiary)
                        Text(s.text)
                            .font(DS.Font.callout)
                            .foregroundStyle(DS.Color.textSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .contentShape(Rectangle())
                    .hoverRow(radius: 10)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
