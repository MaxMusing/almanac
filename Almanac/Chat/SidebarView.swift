import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var app: AppState
    @State private var renamingID: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    SidebarActionRow(icon: .notePencil, title: "New chat", shortcut: "⌘N") {
                        chat.newChat()
                    }
                    SidebarActionRow(icon: .magnifyingGlass, title: "Search chats", shortcut: "⌘K") {
                        DS.Motion.snap { chat.showThreadSearch = true }
                    }
                    .tourAnchor("sidebar-search")
                    SidebarActionRow(
                        icon: .library, title: "Library", shortcut: "⇧⌘F", selected: chat.destination == .library
                    ) {
                        DS.Motion.snap { chat.show(.library) }
                    }
                    .tourAnchor("sidebar-library")
                    SidebarActionRow(icon: .map, title: "Map", shortcut: "⇧⌘M", selected: chat.destination == .map) {
                        DS.Motion.snap { chat.show(.map) }
                    }
                    .tourAnchor("sidebar-map")

                    if let pinned = chat.pinnedThread {
                        SidebarSection(title: "Pinned")
                        ThreadRow(thread: pinned, renamingID: $renamingID)
                    }

                    ForEach(chat.threadGroups()) { group in
                        SidebarSection(title: group.title)
                        ForEach(group.threads) { thread in
                            ThreadRow(thread: thread, renamingID: $renamingID)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.never)

            SidebarFooter()
        }
    }
}

private struct SidebarSection: View {
    let title: String
    var body: some View {
        Text(title)
            .font(DS.Font.captionMedium)
            .foregroundStyle(DS.Color.textTertiary)
            .padding(.horizontal, 10)
            .padding(.top, 18)
            .padding(.bottom, 4)
    }
}

struct SidebarActionRow: View {
    let icon: Icon.Name
    let title: String
    var shortcut: String? = nil
    var selected = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(icon, size: DS.IconSize.m)
                    .foregroundStyle(DS.Color.textPrimary)
                    .frame(width: 18)
                Text(title)
                    .font(DS.Font.ui)
                    .foregroundStyle(DS.Color.textPrimary)
                Spacer(minLength: 4)
                if let shortcut, hovering {
                    KeyHint(keys: shortcut)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: DS.Layout.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        .pointerHover($hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ThreadRow: View {
    @EnvironmentObject private var chat: ChatController
    let thread: ChatThread
    @Binding var renamingID: String?
    @State private var hovering = false
    @State private var draftTitle = ""
    @FocusState private var fieldFocused: Bool

    private var selected: Bool { chat.destination == .chat && chat.selectedThreadID == thread.id }

    var body: some View {
        HStack(spacing: 6) {
            if renamingID == thread.id {
                TextField("Title", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(DS.Font.ui)
                    .focused($fieldFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { renamingID = nil }
                    .onAppear {
                        draftTitle = thread.title
                        fieldFocused = true
                    }
                    .onChange(of: fieldFocused) { _, focused in if !focused { commitRename() } }
            } else {
                Text(thread.title)
                    .font(DS.Font.ui)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if hovering || selected {
                    menu
                        .opacity(hovering ? 1 : 0)
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: DS.Layout.rowHeight)
        .contentShape(Rectangle())
        .hoverRow(selected: selected)
        .tourAnchor("thread-\(thread.title)")
        .onTapGesture { chat.selectThread(thread.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(thread.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { chat.selectThread(thread.id) }
        .accessibilityAction(named: "Rename") { renamingID = thread.id }
        .pointerHover($hovering)
        .contextMenu { menuItems }
    }

    private var menu: some View {
        Menu {
            menuItems
        } label: {
            Icon(.dotsThree, size: DS.IconSize.m, weight: .bold)
                .foregroundStyle(DS.Color.textSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More for “\(thread.title)”")
    }

    @ViewBuilder private var menuItems: some View {
        Button("Rename") { renamingID = thread.id }
        if !thread.isPinned {
            Divider()
            Button("Delete", role: .destructive) { chat.deleteThread(thread.id) }
        }
    }

    private func commitRename() {
        guard renamingID == thread.id else { return }
        if draftTitle != thread.title { chat.renameThread(thread.id, to: draftTitle) }
        renamingID = nil
    }
}

struct SidebarFooter: View {
    @EnvironmentObject private var app: AppState
    /// One row per model or Library item, however many files it downloads.
    @EnvironmentObject private var activity: DownloadActivity
    @Environment(\.motionReduced) private var reduced

    var body: some View {
        VStack(spacing: 8) {
            if let summary = activity.summary {
                DownloadCard(summary: summary)
                    .transition(.nudge(y: 8, reduced: reduced))
            }
            Button {
                app.openSettings()
            } label: {
                HStack(spacing: 10) {
                    Icon(.gear, size: DS.IconSize.m)
                        .frame(width: 18)
                    Text("Settings")
                        .font(DS.Font.ui)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(DS.Color.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: DS.Layout.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .padding(.top, 6)
        .animation(DS.Motion.enter, value: activity.summary != nil)
    }
}

struct DownloadCard: View {
    @EnvironmentObject private var app: AppState
    let summary: DownloadManager.Summary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Icon(
                    summary.failed ? .warningCircle : summary.paused ? .pause : .arrowCircleDown, size: DS.IconSize.s,
                    weight: summary.failed ? .fill : .regular
                )
                .foregroundStyle(summary.failed ? DS.Color.danger : DS.Color.textSecondary)
                Text(summary.title)
                    .font(DS.Font.captionMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if summary.failed {
                    Button("Retry") { app.retryFailedDownloads() }
                        .buttonStyle(.plain)
                        .font(DS.Font.captionMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                } else {
                    if !summary.paused {
                        Text("\(Int(summary.fraction * 100))%")
                            .font(DS.Font.caption.monospacedDigit())
                            .foregroundStyle(DS.Color.textSecondary)
                    }
                    controls
                }
            }
            if !summary.failed {
                ThinProgressBar(value: summary.fraction)
            }
            Text(summary.detail)
                .font(DS.Font.footnote.monospacedDigit())
                .foregroundStyle(DS.Color.textTertiary)
                .lineLimit(summary.failed ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .fill(DS.Color.hover)
        )
    }

    /// Pause or Resume, and Cancel, for everything the card sums up.
    private var controls: some View {
        HStack(spacing: 0) {
            if summary.paused {
                IconButton(icon: .play, help: "Resume", size: 22, iconSize: DS.IconSize.xs) {
                    for id in summary.groupIDs { app.resumeDownload(id) }
                }
            } else {
                IconButton(icon: .pause, help: "Pause", size: 22, iconSize: DS.IconSize.xs) {
                    for id in summary.groupIDs { app.pauseDownload(id) }
                }
            }
            DownloadCancelButton(ids: summary.groupIDs, size: 22, iconSize: DS.IconSize.xs)
        }
        .padding(.trailing, -4)
    }
}
