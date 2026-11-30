import SwiftUI

/// ⌘K: search chats, ChatGPT style. Up/Down to move, Return to open, Esc to close.
struct SearchPalette: View {
    @EnvironmentObject private var chat: ChatController
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    private enum Entry: Identifiable {
        case newChat
        case thread(ChatThread)
        var id: String {
            switch self {
            case .newChat: "new"
            case .thread(let t): t.id
            }
        }
    }

    private var entries: [Entry] {
        let threads = chat.searchThreads(query)
        return (query.isEmpty ? [.newChat] : []) + threads.prefix(40).map { .thread($0) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            DS.Color.scrim
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16))
                        .foregroundStyle(DS.Color.textTertiary)
                    TextField("Search chats…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 17))
                        .focused($focused)
                        .onSubmit(openSelected)
                    IconButton(systemName: "xmark", help: "Close", size: 26, symbolSize: 12) { close() }
                }
                .padding(.horizontal, 18)
                .frame(height: 56)

                Hairline()

                let list = entries
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            if list.isEmpty {
                                Text("No chats match “\(query)”")
                                    .font(DS.Font.callout)
                                    .foregroundStyle(DS.Color.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 40)
                            }
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                                row(entry, selected: index == selection)
                                    .id(index)
                                    .onTapGesture {
                                        selection = index
                                        openSelected()
                                    }
                                    .onHover { if $0 { selection = index } }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 380)
                    .onChange(of: selection) { _, s in proxy.scrollTo(s) }
                }
            }
            .frame(width: 600)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous)
                    .fill(.regularMaterial)
            )
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous)
                    .fill(DS.Color.surface.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous)
                    .strokeBorder(DS.Color.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 40, y: 18)
            .padding(.top, 90)
        }
        .onAppear {
            query = ""
            selection = 0
            focused = true
        }
        .onChange(of: query) { _, _ in selection = 0 }
        .onKeyPress(.downArrow) {
            selection = min(selection + 1, max(entries.count - 1, 0))
            return .handled
        }
        .onKeyPress(.upArrow) {
            selection = max(selection - 1, 0)
            return .handled
        }
        .onExitCommand { close() }
    }

    @ViewBuilder private func row(_ entry: Entry, selected: Bool) -> some View {
        HStack(spacing: 12) {
            switch entry {
            case .newChat:
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 14))
                    .frame(width: 20)
                Text("New chat")
                    .font(DS.Font.callout)
                Spacer()
                KeyHint(keys: "⌘N")
            case .thread(let t):
                Image(systemName: t.isPinned ? "pin" : "bubble.left")
                    .font(.system(size: 13))
                    .foregroundStyle(DS.Color.textSecondary)
                    .frame(width: 20)
                Text(t.title)
                    .font(DS.Font.callout)
                    .lineLimit(1)
                Spacer()
                Text(Self.relative(t.updatedAt))
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
            }
        }
        .foregroundStyle(DS.Color.textPrimary)
        .padding(.horizontal, 12)
        .frame(height: 40)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? DS.Color.selected : .clear)
        )
    }

    private func openSelected() {
        let list = entries
        guard list.indices.contains(selection) else { return }
        switch list[selection] {
        case .newChat: chat.newChat()
        case .thread(let t): chat.selectThread(t.id)
        }
        close()
    }

    private func close() {
        withAnimation(DS.Motion.fade) { chat.showThreadSearch = false }
        chat.composerFocusToken += 1
    }

    static func relative(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
