import Foundation

struct LibrarySearchHit: Identifiable, Hashable, Sendable {
    var id: String { "\(archiveID)|\(path)" }
    var archiveID: String
    var title: String
    var path: String
    var snippet: String?
    var score: Float
    /// For an article found by its name ("Burn" for "first aid for burns"), how many of the
    /// query's words the name has; 0 when full-text search found it.
    var nameWords = 0
}

@MainActor
final class LibraryService: ObservableObject {
    static let shared = LibraryService()

    @Published private(set) var openItems: [(id: String, title: String, path: URL)] = []
    @Published var isSearching = false

    let zim = AlmanacZimLibrary.shared()

    func refreshFromDisk() {
        let fm = FileManager.default
        let dir = AppPaths.library
        let zims =
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension.lowercased() == "zim" } ?? []
        for url in zims {
            let id = url.deletingPathExtension().lastPathComponent
            if openItems.contains(where: { $0.id == id }) { continue }
            do {
                try zim.openPath(url.path, archiveID: id)
                let title = zim.archive(withID: id)?.title() ?? id
                openItems.append((id, title, url))
            } catch {
                print(
                    "Failed to open ZIM \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    func open(url: URL, id: String? = nil) throws {
        let archiveID = id ?? url.deletingPathExtension().lastPathComponent
        try zim.openPath(url.path, archiveID: archiveID)
        let title = zim.archive(withID: archiveID)?.title() ?? archiveID
        if !openItems.contains(where: { $0.id == archiveID }) {
            openItems.append((archiveID, title, url))
        }
    }

    func close(id: String, deleteFile: Bool) {
        guard let item = openItems.first(where: { $0.id == id }) else { return }
        zim.closeArchiveID(id)
        openItems.removeAll { $0.id == id }
        if deleteFile { try? FileManager.default.removeItem(at: item.path) }
    }

    /// Open Library file for a Kiwix name, e.g. "wikipedia_en_100".
    func item(kiwixName: String, flavour: String = "") -> (id: String, title: String, path: URL)? {
        let prefix = flavour.isEmpty ? "\(kiwixName)_" : "\(kiwixName)_\(flavour)_"
        return openItems.first { $0.path.lastPathComponent.hasPrefix(prefix) }
    }

    /// The name shown for an open file: the catalog's when it's one of the catalog's (`LibraryTitles`).
    func displayName(archiveID: String) -> String {
        if MyFilesIndex.owns(archiveID) { return MyFilesIndex.name }
        guard let item = openItems.first(where: { $0.id == archiveID }) else { return "Library" }
        return LibraryTitles.bundled.title(fileName: item.path.lastPathComponent, fileTitle: item.title)
    }

    /// Wikipedias in other languages have their own titles ("维基百科"); the Kiwix file name says it too.
    nonisolated static func isWikipedia(title: String, file: URL) -> Bool {
        title.lowercased().hasPrefix("wikipedia") || file.lastPathComponent.hasPrefix("wikipedia_")
    }

    /// The language of an archive from its Kiwix file name (`wikipedia_de_all_nopic_2026-10.zim` → "de").
    nonisolated static func language(ofFile file: URL) -> String? {
        let parts = file.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard parts.count >= 3, (2...3).contains(parts[1].count), parts[1].allSatisfy({ $0.isASCII && $0.isLowercase })
        else { return nil }
        return String(parts[1])
    }

    /// Languages of the open archives, e.g. ["de", "en"].
    var languages: [String] {
        Array(Set(openItems.compactMap { Self.language(ofFile: $0.path) })).sorted()
    }

    /// "November 2026 edition" from a Kiwix file name like `…_2026-11.zim`.
    func edition(archiveID: String) -> String {
        guard let item = openItems.first(where: { $0.id == archiveID }) else { return "" }
        let name = item.path.deletingPathExtension().lastPathComponent
        let size = (try? item.path.resourceValues(forKeys: [.fileSizeKey]).fileSize).map {
            Format.bytes(Int64($0))
        }
        var parts: [String] = []
        if name.hasPrefix("wikipedia_"), name.contains("_100_") { parts.append("Top 100 articles") }
        if let range = name.range(of: #"\d{4}-\d{2}$"#, options: .regularExpression) {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM"
            if let date = f.date(from: String(name[range])) {
                f.dateFormat = "MMMM yyyy"
                parts.append("\(f.string(from: date)) edition")
            }
        }
        if let size { parts.append(size) }
        return parts.joined(separator: " · ")
    }

    func mainPage(archiveID: String) -> String? {
        zim.archive(withID: archiveID)?.mainPagePath()
    }

    func search(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        isSearching = true
        defer { isSearching = false }
        let hits = zim.searchAll(query, limit: limit).filter { Self.isArticle(title: $0.title, path: $0.path) }
        return hits.prefix(limit).map {
            LibrarySearchHit(
                archiveID: openItems.first?.id ?? "lib",
                title: $0.title,
                path: $0.path,
                snippet: $0.snippet,
                score: $0.score
            )
        }
    }

    /// The open archives, for searching and reading off the main thread.
    var reader: LibraryReader { LibraryReader(zim: zim, archiveIDs: openItems.map(\.id), myFiles: MyFiles.shared.index) }

    func searchAttributed(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        reader.search(query, limit: limit)
    }

    private nonisolated static let nonArticlePrefixes = [
        "Category:", "File:", "Template:", "Wikipedia:", "Help:", "Portal:", "Module:", "Draft:", "Special:",
    ]

    /// Search should only cite real articles, not category or file pages.
    nonisolated static func isArticle(title: String, path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return !nonArticlePrefixes.contains { title.hasPrefix($0) || name.hasPrefix($0) }
    }

    func readPlain(archiveID: String, path: String, maxChars: Int = 4000) -> String? {
        reader.readPlain(archiveID: archiveID, path: path, maxChars: maxChars)
    }

    /// Article body as readable text: no head, scripts, tables, or reference markers.
    nonisolated static func plainText(fromHTML html: String) -> String {
        var s = html
        if let body = s.range(of: "<body", options: .caseInsensitive) { s = String(s[body.lowerBound...]) }
        let drop = [
            #"<(script|style|noscript|table|figure|math)\b[\s\S]*?</\1>"#,
            #"<sup\b[^>]*class="[^"]*reference[^"]*"[\s\S]*?</sup>"#,
            #"<div\b[^>]*class="[^"]*(hatnote|navbox|reflist|thumb|shortdescription)[^"]*"[\s\S]*?</div>"#,
            #"<h1\b[\s\S]*?</h1>"#,
        ]
        for pattern in drop {
            s = s.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(
            of: #"</(p|h[2-6]|li|dd|dt|div|section)>|<br\s*/?>"#, with: "\n",
            options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: #"\[\d+\]|\[citation needed\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[ \t\x{00A0}]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*\n\s*"#, with: "\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        for (k, v) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        let re = try? NSRegularExpression(pattern: #"&#(x?)([0-9a-fA-F]+);"#)
        let ns = out as NSString
        var result = ""
        var last = 0
        for m in re?.matches(in: out, range: NSRange(location: 0, length: ns.length)) ?? [] {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let hex = ns.substring(with: m.range(at: 1)) == "x"
            let num = ns.substring(with: m.range(at: 2))
            if let code = UInt32(num, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
            }
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    func readHTML(archiveID: String, path: String) -> (title: String, html: Data, mime: String)? {
        reader.readHTML(archiveID: archiveID, path: path)
    }

}

/// libzim archives are safe to read from any thread, the bridge locks its archive table, and
/// each archive's searches take turns inside the bridge.
extension AlmanacZimLibrary: @unchecked Sendable {}

/// Searches and reads a fixed set of open archives. Safe to use off the main thread, so
/// tool calls don't stall the UI while an answer starts.
struct LibraryReader: Sendable {
    let zim: AlmanacZimLibrary
    let archiveIDs: [String]
    /// How many archives a query searches at once.
    var fanOut = ArchiveFanOut.standard
    /// The user's own files, searched after the archives and merged with them (see `MyFilesIndex`).
    var myFiles: MyFilesIndex?

    func search(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let lists = eachArchive { id, archive in
            archive.search(query, limit: limit).filter { LibraryService.isArticle(title: $0.title, path: $0.path) }
                .map { LibrarySearchHit(archiveID: id, title: $0.title, path: $0.path, snippet: $0.snippet, score: $0.score) }
        }
        return LibraryQuery.merge(lists + ownHits(query, limit: limit), limit: limit)
    }

    /// My files' hits as one more list to merge, after the archives' so that without any the
    /// results are exactly as before.
    private func ownHits(_ query: String, limit: Int) -> [[LibrarySearchHit]] {
        guard let myFiles, !Task.isCancelled else { return [] }
        let hits = myFiles.search(query, limit: limit)
        return hits.isEmpty ? [] : [hits]
    }

    /// `search` off the calling actor. Cancelling the caller skips the archives not yet
    /// searched, so a query typed over doesn't keep the cores busy.
    func searchInBackground(_ query: String, limit: Int) async -> [LibrarySearchHit] {
        let task = Task.detached(priority: .userInitiated) { search(query, limit: limit) }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// `work` for each archive still open, `fanOut.width` at a time, in `archiveIDs` order, so
    /// `LibraryQuery.merge` breaks ties exactly as when they ran one after another.
    private func eachArchive(
        _ work: @escaping @Sendable (String, AlmanacZimArchive) -> [LibrarySearchHit]
    ) -> [[LibrarySearchHit]] {
        let (zim, ids) = (zim, archiveIDs)
        let lists = fanOut.map(ids.count) { i -> [LibrarySearchHit]? in zim.archive(withID: ids[i]).map { work(ids[i], $0) } }
        // nil for an archive closed since, or one skipped once the caller was cancelled.
        return lists.compactMap { $0 ?? nil }
    }

    /// Search for the agent's queries, which read like questions ("how to do CPR on an adult
    /// steps"). Besides full-text search, each archive gives the articles the query names
    /// ("Burn" for "first aid for burns", "CPR" → "Cardiopulmonary resuscitation") and, when
    /// the whole query finds too little, the results of looser queries (see `LibraryQuery`).
    func find(_ query: String, limit: Int) -> [LibrarySearchHit] {
        let words = LibraryQuery.words(query)
        guard !words.isEmpty else { return search(query, limit: limit) }
        let tokens = LibraryQuery.tokens(query)
        let terms = FindTerms(
            query: query, tokens: tokens, keyWords: LibraryQuery.keyWords(words), phrases: LibraryQuery.phrases(tokens))
        let lists = eachArchive { id, archive in find(terms, in: archive, archiveID: id, limit: limit) }
        return LibraryQuery.merge(lists + ownHits(query, limit: limit), limit: limit)
    }

    /// What `find` needs from the query, worked out once rather than for every archive.
    private struct FindTerms: Sendable {
        let query: String
        let tokens: [String]
        let keyWords: [String]
        let phrases: [String]
    }

    private func find(_ terms: FindTerms, in archive: AlmanacZimArchive, archiveID: String, limit: Int) -> [LibrarySearchHit] {
        let (key, counts) = LibraryQuery.counted(terms.keyWords) { archive.estimatedMatches($0) }
        var hits: [LibrarySearchHit] = []
        var seen = Set<String>()
        func add(_ hit: AlmanacZimHit, nameWords: Int = 0) {
            guard LibraryService.isArticle(title: hit.title, path: hit.path), seen.insert(hit.path).inserted else { return }
            hits.append(
                LibrarySearchHit(
                    archiveID: archiveID, title: hit.title, path: hit.path, snippet: hit.snippet, score: hit.score,
                    nameWords: nameWords))
        }
        func lookUp(_ name: String) -> Bool {
            guard let hit = LibraryQuery.nameVariants(name).lazy.compactMap({ archive.article(named: $0) }).first
            else { return false }
            add(hit, nameWords: LibraryQuery.weight(ofName: name))
            return true
        }
        var foundPhrase = false
        for phrase in terms.phrases where lookUp(phrase) { foundPhrase = true }
        // One word names the topic only when no longer name did ("Heat stroke", not "Stroke"):
        // the rarest key word with an article ("Bleeding" once "cut" has none).
        if !foundPhrase {
            for word in LibraryQuery.topics(key, counts: counts) where lookUp(word) { break }
        }
        let named = hits.count
        for hit in archive.search(terms.query, limit: limit) { add(hit) }
        for fallback in LibraryQuery.fallbacks(tokens: terms.tokens, keyWords: key, counts: counts) where hits.count - named < limit {
            for hit in archive.search(fallback, limit: limit) { add(hit) }
        }
        return hits
    }

    /// The text of a hit from My files to pick passages from; nil for an archive's article.
    func ownText(_ hit: LibrarySearchHit) -> String? {
        MyFilesIndex.owns(hit.archiveID) ? myFiles?.passage(path: hit.path) : nil
    }

    func readHTML(archiveID: String, path: String) -> (title: String, html: Data, mime: String)? {
        guard let content = zim.archive(withID: archiveID)?.content(atPath: path) else { return nil }
        return (content.title, content.data, content.mimeType)
    }

    func readPlain(archiveID: String, path: String, maxChars: Int = 4000) -> String? {
        if MyFilesIndex.owns(archiveID) { return myFiles?.readText(path: path).map { String($0.prefix(maxChars)) } }
        guard let content = readHTML(archiveID: archiveID, path: path) else { return nil }
        let text = LibraryService.plainText(fromHTML: String(decoding: content.html, as: UTF8.self))
        return String(text.prefix(maxChars))
    }
}
