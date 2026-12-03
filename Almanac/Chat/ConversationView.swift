import SwiftUI
import UniformTypeIdentifiers

/// Sending, switching threads and ⌘N all snap: they happen all day, so the empty state and
/// the conversation swap in one frame.
struct ConversationView: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var app: AppState
    @Environment(\.motionReduced) private var reduced
    /// Auto-scroll follows the answer only while the reader is at the bottom.
    @State private var following = true
    /// Files or a photo are being dragged over the conversation.
    @State private var dropTargeted = false
    /// A place link in an answer (`MapLink`) opens the Map page there, as a citation chip opens
    /// the reader.
    @State private var mapLinks: MapLinkOpener?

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
            } else {
                messageList
                    .environment(\.openMapLink, mapLinks)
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
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { chat.acceptDrop($0) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(DS.Color.accent.opacity(0.5), lineWidth: 2)
                    .padding(DS.Space.s)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if let image = chat.previewImage {
                ImagePreviewOverlay(image: image) { chat.previewImage = nil }
            }
        }
        .onAppear {
            guard mapLinks == nil else { return }
            let chat = chat
            let maps = app.maps
            mapLinks = MapLinkOpener { link in
                DS.Motion.snap { chat.show(.map) }
                maps.controller.open(link)
            }
        }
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

    private var actions: MessageActions {
        let chat = chat
        let app = app
        return MessageActions(
            copy: { chat.copy($0) }, regenerate: { chat.regenerate() }, openCitation: { chat.openCitation($0) },
            edit: { chat.editMessage($0.id, to: $1) },
            setEditing: { chat.editingMessageID = $0 },
            openMemory: { app.openSettings(.memory) },
            openImage: { chat.previewImage = $0 })
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let count = chat.messages.count
                    ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, message in
                        row(message, isLast: index == count - 1)
                            .padding(.top, index == 0 ? 0 : spacing(before: message, index: index))
                            .id(message.id)
                    }
                    ZStack {
                        if let error = chat.generationError, !chat.isGenerating {
                            GenerationErrorView(message: error) { chat.regenerate() }
                                .padding(.top, 16)
                                .transition(.nudge(y: DS.Motion.nudge, reduced: reduced))
                        }
                    }
                    .animation(DS.Motion.enter, value: chat.generationError)
                    Color.clear.frame(height: 28).id("bottom")
                }
                .frame(maxWidth: DS.Layout.column)
                .padding(.horizontal, DS.Layout.gutter)
                .padding(.top, 28)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .modifier(BottomFollowing(following: $following, live: chat.live, proxy: proxy))
            // A fresh scroll view per thread opens at the bottom on its first frame.
            .id(chat.selectedThreadID)
            .onChange(of: chat.selectedThreadID) { _, _ in following = true }
            .onChange(of: chat.messages.count) { _, _ in
                following = true
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    @ViewBuilder private func row(_ message: ChatMessage, isLast: Bool) -> some View {
        let copied = chat.copiedMessageID == message.id
        if message.role == .user {
            UserMessageView(
                message: message, copied: copied, canEdit: !chat.isGenerating,
                editing: chat.editingMessageID == message.id, actions: actions
            )
            .equatable()
        } else {
            AssistantMessageView(
                message: message, isLast: isLast, copied: copied,
                live: message.isStreaming ? chat.live : LiveAnswer.idle, actions: actions
            )
            .equatable()
        }
    }

    private func spacing(before message: ChatMessage, index: Int) -> CGFloat {
        let previous = chat.messages[index - 1]
        if message.role == .user { return previous.role == .user ? 8 : 28 }
        return 20
    }
}

/// Keeps the newest text in view while the answer streams, unless the user scrolled up to read.
private struct BottomFollowing: ViewModifier {
    @Binding var following: Bool
    let live: LiveAnswer
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                // Pinned to the bottom edge while following, so growth scrolls in the same layout pass.
                .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 24
                } action: { _, atBottom in
                    if following != atBottom { following = atBottom }
                }
        } else {
            content
                .onAppear { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
                .background(StreamFollower(live: live, proxy: proxy))
        }
    }
}

/// macOS 14: scrolls with each streamed update. Observes only the live answer, so the
/// conversation itself doesn't re-render per token.
private struct StreamFollower: View {
    @ObservedObject var live: LiveAnswer
    let proxy: ScrollViewProxy

    var body: some View {
        Color.clear
            .onChange(of: live.message?.content.count ?? 0) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
    }
}

/// Quiet line above the composer when the model isn't ready.
struct ModelStatusPill: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var downloads: DownloadManager
    @Environment(\.motionReduced) private var reduced

    /// Animates when the kind of status changes, not on every download percent.
    private var kind: Int {
        switch chat.modelStatus {
        case .loading, .repairing: 1
        case .downloading: 2
        case .failed: 3
        case .none, .ready: 0
        }
    }

    var body: some View {
        Group {
            switch chat.modelStatus {
            case .loading(let name):
                pill {
                    Spinner(size: 12)
                    Text("Loading \(name)…")
                }
            case .repairing(let name):
                pill {
                    Spinner(size: 12)
                    Text("Getting a few missing files for \(name)…")
                }
            case .downloading(let name, let fraction):
                let group = app.activeModel.flatMap { downloads.group($0.id) }
                let shown = group?.fraction ?? fraction
                pill {
                    ProgressRing(value: shown ?? 0, size: 13)
                    Text(
                        "\(name) \(downloadVerb(group))\(shown.map { " · \(Int($0 * 100))%" } ?? ""). Until it's ready, Almanac searches your Library."
                    )
                }
            case .failed(let name, let message):
                pill {
                    Icon(.warning, size: DS.IconSize.s, weight: .fill)
                        .foregroundStyle(DS.Color.warning)
                    Text("Couldn't load \(name). \(message)")
                    Button("Try again") { Task { await app.warmEngine() } }
                        .buttonStyle(.plain)
                        .font(DS.Font.captionMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                        .underline()
                    // "You can pick another model in Settings": straight to Models.
                    if message.contains("Settings") {
                        Button("Open Settings") { app.openSettings(.models) }
                            .buttonStyle(.plain)
                            .font(DS.Font.captionMedium)
                            .foregroundStyle(DS.Color.textPrimary)
                            .underline()
                    }
                }
            case .none, .ready:
                EmptyView()
            }
        }
        .transition(.nudge(y: DS.Motion.nudge, reduced: reduced))
        .animation(DS.Motion.enter, value: kind)
    }

    private func downloadVerb(_ group: DownloadGroup?) -> String {
        switch group?.state {
        case .paused?: "is paused"
        case .waiting?: "is waiting for a connection"
        default: "is downloading"
        }
    }

    private func pill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule(style: .continuous).fill(DS.Color.surfaceSecondary))
            .overlay(Capsule(style: .continuous).strokeBorder(DS.Color.borderLight, lineWidth: 1))
    }
}

/// Three starter prompts from `StarterPrompts`, picked by `ChatController` for each new chat.
struct SuggestionList: View {
    @EnvironmentObject private var chat: ChatController

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(chat.starters, id: \.text) { s in
                Button {
                    chat.send(s.text)
                } label: {
                    HStack(spacing: 12) {
                        Icon(s.icon, size: DS.IconSize.m)
                            .frame(width: 18)
                            .foregroundStyle(DS.Color.textTertiary)
                        Text(s.text)
                            .font(DS.Font.callout)
                            .foregroundStyle(DS.Color.textSecondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle(radius: DS.Radius.rowLarge))
            }
        }
    }
}
