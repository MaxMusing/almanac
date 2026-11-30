import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var library: LibraryService

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Almanac")
                    .font(.system(size: 20, weight: .semibold, design: .serif))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Button {
                chat.newChat()
            } label: {
                Label("New chat", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(
                RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04))
            )
            .padding(.horizontal, 10)

            Button {
                chat.showThreadSearch = true
            } label: {
                Label("Search chats", systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.top, 4)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(groupedKeys, id: \.self) { key in
                        Text(key)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 18)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                        ForEach(grouped[key] ?? []) { thread in
                            threadRow(thread)
                        }
                    }
                }
                .padding(.bottom, 12)
            }

            VStack(spacing: 6) {
                if let active = downloads.items.first(where: { $0.state == .running || $0.state == .verifying }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(active.label)
                            .font(.caption2)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                        ProgressView(value: active.fraction)
                            .progressViewStyle(.linear)
                    }
                    .padding(.horizontal, 14)
                }
                HStack {
                    Circle()
                        .fill(library.openItems.isEmpty ? Color.orange : Color.green.opacity(0.85))
                        .frame(width: 7, height: 7)
                    Text(library.openItems.isEmpty ? "Library downloading…" : "Library ready")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Settings") { app.showSettings = true }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(Color.primary.opacity(0.03))
        }
        .background(Color.primary.opacity(0.02))
        .sheet(isPresented: $chat.showThreadSearch) {
            ThreadSearchSheet()
                .frame(width: 420, height: 360)
        }
    }

    private var grouped: [String: [ChatThread]] {
        let cal = Calendar.current
        var dict: [String: [ChatThread]] = [:]
        for t in chat.filteredThreads() {
            let key: String
            if t.isPinned { key = "Pinned" }
            else if cal.isDateInToday(t.updatedAt) { key = "Today" }
            else if cal.isDateInYesterday(t.updatedAt) { key = "Yesterday" }
            else { key = "Earlier" }
            dict[key, default: []].append(t)
        }
        return dict
    }

    private var groupedKeys: [String] {
        ["Pinned", "Today", "Yesterday", "Earlier"].filter { grouped[$0] != nil }
    }

    private func threadRow(_ thread: ChatThread) -> some View {
        Button {
            chat.selectThread(thread.id)
        } label: {
            Text(thread.title)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(chat.selectedThreadID == thread.id ? Color.primary.opacity(0.08) : .clear)
                )
                .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !thread.isPinned {
                Button("Delete", role: .destructive) {
                    try? chat.db.deleteThread(id: thread.id)
                    chat.reloadThreads()
                }
            }
        }
    }
}

struct ThreadSearchSheet: View {
    @EnvironmentObject private var chat: ChatController
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Search chats")
                .font(.headline)
            TextField("Search", text: $q)
                .textFieldStyle(.roundedBorder)
                .onAppear { chat.searchQuery = "" }
                .onChange(of: q) { _, v in chat.searchQuery = v }
            List(chat.filteredThreads()) { t in
                Button(t.title) {
                    chat.selectThread(t.id)
                    chat.searchQuery = ""
                    dismiss()
                }
            }
            .listStyle(.plain)
        }
        .padding()
    }
}
