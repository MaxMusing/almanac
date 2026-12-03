import Foundation

/// My files as one more source beside the Library's archives, under the reserved archive id
/// `myfiles`, with paths like `<fileID>#p12` (see `MyFilePath`). `LibraryReader` searches it with
/// the archives and merges its hits the same way, so the agent's tools, citations and the
/// Library's search treat a user's file like any article.
struct MyFilesIndex: Sendable {
    static let archiveID = "myfiles"
    static let name = "My files"

    let store: MyFilesStore
    /// The files when the index was made, for title suggestions.
    var files: [MyFile] = []

    static func owns(_ archiveID: String) -> Bool { archiveID == Self.archiveID }

    /// A file's start: its first page, or its first passage.
    static func ref(for file: MyFile) -> ArticleRef {
        let path = MyFilePath(fileID: file.id, anchor: file.kind == .pdf ? .page(1) : .section(0))
        return ArticleRef(archiveID: archiveID, path: path.text, title: file.title)
    }

    /// "Apartment lease, page 12" for a PDF's page; the file's title otherwise.
    static func title(_ title: String, page: Int?) -> String {
        page.map { "\(title), page \($0)" } ?? title
    }

    // MARK: Search

    /// Passages that match the query, one per PDF page or passage, best first.
    func search(_ query: String, limit: Int) -> [LibrarySearchHit] {
        guard limit > 0, let match = Self.matchQuery(query) else { return [] }
        let rows = (try? store.matches(match, limit: max(limit * 4, 24))) ?? []
        return Self.hits(rows, query: query, limit: limit)
    }

    /// The query's words as an FTS5 query that matches any of them, each quoted: "a" OR "b".
    static func matchQuery(_ query: String) -> String? {
        var words: [String] = []
        for word in LibraryQuery.words(query) {
            for piece in word.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where !words.contains(String(piece)) {
                words.append(String(piece))
            }
        }
        guard !words.isEmpty else { return nil }
        return words.prefix(12).map { "\"\($0)\"" }.joined(separator: " OR ")
    }

    /// Matches as hits: only passages whose file title and text hold at least half the query's
    /// terms (as `LibrarySearchTool.isRelevant` asks of an article's opening), one per page or
    /// passage. Their score is 1 plus that share, above any full-text score from an archive
    /// (0 to 1), so in `LibraryQuery.merge` a passage that matches well comes before articles
    /// that only mention the words, and after articles the query names. A file whose title has
    /// the query's key words counts as named, like an article found by its name. Ties keep
    /// BM25 order, so results are always the same.
    static func hits(_ rows: [MyFilesStore.Match], query: String, limit: Int) -> [LibrarySearchHit] {
        let terms = Set(TextMatch.terms(query))
        guard !terms.isEmpty else { return [] }
        var kept: [(hit: LibrarySearchHit, order: Int)] = []
        var seen = Set<String>()
        for (order, row) in rows.enumerated() {
            let covered = terms.intersection(TextMatch.terms(row.title + "\n" + row.text)).count
            guard covered * 2 >= terms.count else { continue }
            let path = MyFilePath(fileID: row.fileID, anchor: row.page.map { .page($0) } ?? .section(row.ordinal)).text
            guard seen.insert(path).inserted else { continue }
            let hit = LibrarySearchHit(
                archiveID: archiveID, title: title(row.title, page: row.page), path: path, snippet: row.snippet,
                score: 1 + Float(covered) / Float(terms.count), nameWords: nameWords(title: row.title, query: query))
            kept.append((hit, order))
        }
        let ranked = kept.sorted { a, b in
            a.hit.score != b.hit.score ? a.hit.score > b.hit.score : a.order < b.order
        }
        return ranked.prefix(limit).map(\.hit)
    }

    /// How many of the query's key words are in a file's title.
    static func nameWords(title: String, query: String) -> Int {
        let titleTerms = Set(TextMatch.terms(title))
        return LibraryQuery.keyWords(LibraryQuery.words(query)).filter { word in
            let terms = TextMatch.terms(word)
            return !terms.isEmpty && terms.allSatisfy(titleTerms.contains)
        }.count
    }

    /// Files whose title has the query in it, for the Library's title suggestions.
    func suggest(_ query: String, limit: Int) -> [LibrarySearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return files.filter { $0.status == .ready && $0.title.lowercased().contains(q) }.prefix(limit).map { file in
            let ref = Self.ref(for: file)
            return LibrarySearchHit(archiveID: ref.archiveID, title: ref.title, path: ref.path, snippet: nil, score: 1)
        }
    }

    // MARK: Reading

    /// What a search result shows: the matching page of a PDF, or the matching passage.
    func passage(path: String) -> String? {
        let text = own(path).map(\.text).joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    /// What `read` gets: the page or passage with the passage before and after it.
    func readText(path: String) -> String? {
        let chunks = readChunks(path: path)
        return chunks.isEmpty ? nil : chunks.map(\.text).joined(separator: "\n")
    }

    /// The passages `readText` joins, with their pages and whether each was read from a scan.
    func readChunks(path: String) -> [MyFileChunk] {
        guard let target = MyFilePath(path) else { return [] }
        let chunks = own(path)
        guard let first = chunks.first?.ordinal, let last = chunks.last?.ordinal else { return [] }
        return (try? store.chunks(fileID: target.fileID, ordinals: max(0, first - 1)...(last + 1))) ?? chunks
    }

    private func own(_ path: String) -> [MyFileChunk] {
        guard let target = MyFilePath(path) else { return [] }
        switch target.anchor {
        case .page(let page): return (try? store.chunks(fileID: target.fileID, page: page)) ?? []
        case .section(let section): return (try? store.chunks(fileID: target.fileID, ordinals: section...section)) ?? []
        }
    }
}

extension MyFiles {
    /// My files for `LibraryReader`, or nil while there are none.
    var index: MyFilesIndex? { files.isEmpty ? nil : MyFilesIndex(store: store, files: files) }
}
