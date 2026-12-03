import AppKit
import SwiftUI

/// "My files" on the Library page: the user's own documents, which answers read and cite like
/// the rest of the Library. Add files… or drop them on the page. Click to select, double-click
/// or Return to open; Delete or the row's menu removes one, after asking.
struct MyFilesShelf: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @ObservedObject private var myFiles = MyFiles.shared
    @State private var selected: String?
    @State private var removing: MyFile?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                SectionHeader(title: "My files")
                if myFiles.hasFiles {
                    Button("Add files…") { MyFilesPanel.choose() }
                        .buttonStyle(GhostButtonStyle(height: 26))
                }
            }
            .padding(.horizontal, 10)
            if myFiles.files.isEmpty {
                empty
            } else {
                list
            }
            ForEach(myFiles.notices, id: \.self) { notice in
                Text(notice)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
        }
        .onChange(of: myFiles.highlighted) { _, id in
            if let id { selected = id }
        }
        .alert(
            "Remove “\(removing?.title ?? "")”?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Remove from This Mac", role: .destructive) {
                if let file = removing { remove(file) }
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("Almanac deletes its copy. The original stays where it is.")
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add PDFs, notes and documents. Almanac reads them here, on this Mac.")
                .font(DS.Font.callout)
                .foregroundStyle(DS.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add files…") { MyFilesPanel.choose() }
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var list: some View {
        VStack(spacing: 2) {
            ForEach(myFiles.files) { file in
                MyFileRow(
                    file: file, progress: myFiles.progress[file.id], selected: selected == file.id,
                    select: {
                        selected = file.id
                        focused = true
                    },
                    open: { open(file) }, remove: { removing = file })
            }
        }
        .padding(6)
        .cardSurface()
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onDeleteCommand {
            if let id = selected, let file = myFiles.file(id: id) { removing = file }
        }
        .onKeyPress(.return) {
            guard let id = selected, let file = myFiles.file(id: id) else { return .ignored }
            open(file)
            return .handled
        }
    }

    private func open(_ file: MyFile) {
        browser.openArticle(MyFilesIndex.ref(for: file))
    }

    private func remove(_ file: MyFile) {
        if selected == file.id { selected = nil }
        removing = nil
        myFiles.remove(id: file.id)
    }
}

private struct MyFileRow: View {
    let file: MyFile
    let progress: MyFileProgress?
    let selected: Bool
    let select: () -> Void
    let open: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Icon(.fileText, size: DS.IconSize.l)
                .foregroundStyle(DS.Color.textSecondary)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).fill(DS.Color.bubble))
            VStack(alignment: .leading, spacing: 2) {
                Text(file.title)
                    .font(DS.Font.calloutMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if file.status == .indexing {
                        Spinner(size: 10)
                    }
                    Text(file.detail(progress: progress))
                        .lineLimit(1)
                }
                .font(DS.Font.caption)
                .foregroundStyle(file.status == .failed ? DS.Color.textSecondary : DS.Color.textTertiary)
            }
            Spacer(minLength: 8)
            Menu {
                menuItems
            } label: {
                Icon(.dotsThree, size: DS.IconSize.m, weight: .bold)
                    .foregroundStyle(DS.Color.textSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More for “\(file.title)”")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .hoverRow(selected: selected, radius: DS.Radius.rowLarge)
        .onTapGesture(count: 2, perform: open)
        .simultaneousGesture(TapGesture().onEnded(select))
        .contextMenu { menuItems }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, open)
        .accessibilityAction(named: "Remove", remove)
    }

    @ViewBuilder private var menuItems: some View {
        Button("Open", action: open)
        Divider()
        Button("Remove from This Mac…", role: .destructive, action: remove)
    }
}

/// Add files…: several at once, only the kinds My files reads.
@MainActor
enum MyFilesPanel {
    static func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = MyFileKind.contentTypes
        panel.prompt = "Add"
        panel.message = "Almanac keeps its own copy of each file, on this Mac."
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await MyFiles.shared.importFiles(urls) }
    }
}

/// Files dropped anywhere on a page go to My files, with a quiet outline while they hover.
struct MyFilesDropTarget: ViewModifier {
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                Task { await MyFiles.shared.importFiles(files) }
                return true
            } isTargeted: {
                targeted = $0
            }
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(DS.Color.accent, lineWidth: 2)
                    .padding(8)
                    .opacity(targeted ? 1 : 0)
                    .animation(DS.Motion.hover, value: targeted)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func myFilesDropTarget() -> some View { modifier(MyFilesDropTarget()) }
}

/// My files in the reader panel's Library overview, under the collections.
struct MyFilesOverview: View {
    @EnvironmentObject private var chat: ChatController
    @ObservedObject private var myFiles = MyFiles.shared

    var body: some View {
        if myFiles.hasFiles {
            VStack(alignment: .leading, spacing: 2) {
                SectionHeader(title: "My files")
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                ForEach(myFiles.files) { file in
                    Button {
                        let ref = MyFilesIndex.ref(for: file)
                        chat.openCitation(
                            Citation(id: UUID().uuidString, index: 0, title: ref.title, path: ref.path, archiveID: ref.archiveID, snippet: nil))
                    } label: {
                        HStack(spacing: 10) {
                            Icon(.fileText, size: DS.IconSize.s)
                                .foregroundStyle(DS.Color.textTertiary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.title)
                                    .font(DS.Font.calloutMedium)
                                    .foregroundStyle(DS.Color.textPrimary)
                                    .lineLimit(1)
                                Text(file.detail(progress: myFiles.progress[file.id]))
                                    .font(DS.Font.caption)
                                    .foregroundStyle(DS.Color.textTertiary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle(radius: DS.Radius.rowLarge))
                }
            }
        }
    }
}
