import SwiftUI

/// Search as you type: title matches come back on each keystroke, full-text matches follow
/// once typing pauses. Earlier results stay on screen until new ones arrive, so the list never blinks.
@MainActor
final class LibrarySearchModel: ObservableObject {
    @Published private(set) var query = ""
    @Published private(set) var titles: [LibrarySearchHit] = []
    @Published private(set) var mentions: [LibrarySearchHit] = []
    @Published private(set) var searchingText = false
    @Published private(set) var finished = false
    @Published var selection = 0
    /// The queries `titles` and `mentions` were found for; they lag `query` while typing.
    private var titlesQuery = ""
    private var mentionsQuery = ""
    /// Called when fresh results for the current query arrive (Return before they did).
    var onFreshResults: (() -> Void)?
    private var task: Task<Void, Never>?

    var all: [LibrarySearchHit] { titles + mentions }

    func update(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q != query else { return }
        query = q
        selection = 0
        task?.cancel()
        guard !q.isEmpty else {
            titles = []
            mentions = []
            titlesQuery = ""
            mentionsQuery = ""
            searchingText = false
            finished = false
            return
        }
        let reader = LibraryService.shared.reader
        searchingText = true
        finished = false
        task = Task {
            let found = await Task.detached(priority: .userInitiated) { reader.suggest(q, limit: 8) }.value
            guard !Task.isCancelled else { return }
            titles = found
            titlesQuery = q
            if !found.isEmpty { onFreshResults?() }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            let full = await reader.searchInBackground(q, limit: 24)
            guard !Task.isCancelled else { return }
            let shown = Set(found.map(\.id))
            mentions = full.filter { !shown.contains($0.id) }
            mentionsQuery = q
            searchingText = false
            finished = true
            onFreshResults?()
        }
    }

    func move(_ delta: Int) {
        let count = all.count
        guard count > 0 else { return }
        selection = min(max(selection + delta, 0), count - 1)
    }

    /// The highlighted result, only once it belongs to what's in the field, so Return right after
    /// typing never opens the previous query's top hit.
    var selectedHit: LibrarySearchHit? {
        guard titlesQuery == query else { return nil }
        if titles.indices.contains(selection) { return titles[selection] }
        let i = selection - titles.count
        return mentionsQuery == query && mentions.indices.contains(i) ? mentions[i] : nil
    }

    /// Fresh results are still on their way for the current query.
    var isPending: Bool { !query.isEmpty && (titlesQuery != query || (titles.isEmpty && mentionsQuery != query)) }
}

struct LibrarySearchResultsView: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var library: LibraryService
    @ObservedObject var search: LibrarySearchModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if search.all.isEmpty {
                        empty
                    } else {
                        if !search.titles.isEmpty {
                            section("Articles")
                            ForEach(Array(search.titles.enumerated()), id: \.element.id) { i, hit in
                                row(hit, index: i, showSnippet: false)
                            }
                        }
                        if !search.mentions.isEmpty {
                            section("Mentions")
                            ForEach(Array(search.mentions.enumerated()), id: \.element.id) { i, hit in
                                row(hit, index: search.titles.count + i, showSnippet: true)
                            }
                        }
                        if search.searchingText {
                            HStack(spacing: 8) {
                                Spinner(size: 11)
                                Text("Searching inside articles…")
                                    .font(DS.Font.caption)
                                    .foregroundStyle(DS.Color.textTertiary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 14)
                        }
                    }
                }
                .frame(maxWidth: DS.Layout.column, alignment: .leading)
                .padding(.horizontal, DS.Layout.gutter)
                .padding(.top, 20)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: search.selection) {
                if let hit = search.selectedHit { proxy.scrollTo(hit.id) }
            }
        }
    }

    private func section(_ title: String) -> some View {
        SectionHeader(title: title)
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 6)
    }

    private func row(_ hit: LibrarySearchHit, index: Int, showSnippet: Bool) -> some View {
        Button {
            browser.openArticle(ArticleRef(archiveID: hit.archiveID, path: hit.path, title: hit.title))
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Icon(.fileText, size: DS.IconSize.s)
                    .foregroundStyle(DS.Color.textTertiary)
                    .frame(width: 16)
                    .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 4 }
                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.title)
                        .font(DS.Font.calloutMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                        .lineLimit(1)
                    if showSnippet, let snippet = hit.snippet, !snippet.isEmpty {
                        Text(Self.highlighted(snippet))
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.Color.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if library.openItems.count > 1 || MyFilesIndex.owns(hit.archiveID) {
                    Text(library.displayName(archiveID: hit.archiveID))
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, showSnippet ? 9 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(selected: search.selection == index))
        .accessibilityAddTraits(search.selection == index ? .isSelected : [])
        .id(hit.id)
    }

    @ViewBuilder private var empty: some View {
        if search.finished {
            VStack(spacing: 6) {
                Text("No results for “\(search.query)”")
                    .font(DS.Font.headline)
                    .foregroundStyle(DS.Color.textPrimary)
                Text("Try fewer or different words.")
                    .font(DS.Font.ui)
                    .foregroundStyle(DS.Color.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        } else {
            HStack(spacing: 8) {
                Spinner(size: 11)
                Text("Searching…")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        }
    }

    /// Full-text snippets mark matches with `<b>`; show those in the primary text color.
    static func highlighted(_ snippet: String) -> AttributedString {
        var out = AttributedString()
        let flat = snippet.replacingOccurrences(of: "\n", with: " ")
        let parts = flat.components(separatedBy: "<b>")
        for (i, part) in parts.enumerated() {
            if i == 0 {
                out += plain(part)
                continue
            }
            let pieces = part.components(separatedBy: "</b>")
            var bold = plain(pieces[0])
            bold.foregroundColor = DS.Color.textPrimary
            out += bold
            if pieces.count > 1 { out += plain(pieces.dropFirst().joined(separator: "")) }
        }
        return out
    }

    private static func plain(_ s: String) -> AttributedString {
        AttributedString(LibraryService.decodeEntities(s))
    }
}
