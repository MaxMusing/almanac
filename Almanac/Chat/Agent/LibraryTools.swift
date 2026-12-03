import Foundation

/// `search`: the model's own keyword queries against every open archive. Each result comes
/// back with a short id, the article's opening and the paragraphs that best match.
struct LibrarySearchTool: AgentTool {
    let reader: LibraryReader
    /// "Wikipedia" when a Wikipedia archive is open, otherwise "your Library".
    let libraryName: String
    /// Display names by archive id, e.g. "WikiMed".
    let archiveNames: [String: String]
    /// Languages of the open archives (ISO 639-1), e.g. ["de"].
    var languages: [String] = []

    var spec: EngineToolSpec {
        let note = Self.languageNote(languages).map { " " + $0 } ?? ""
        return EngineToolSpec(
            name: "search",
            description:
                "Search the offline Library (\(libraryName) and more). Call before answering any question about facts or how things work, even if you know the answer. Returns numbered articles."
                + note,
            parametersJSONSchema: [
                "type": "object",
                "properties": [
                    "queries": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "1–3 keyword queries, e.g. [\"emu diet\"]",
                    ]
                ],
                "required": ["queries"],
            ])
    }

    /// Only for a Library that isn't all English: search works on the articles' own words, so
    /// queries go in their language, while the answer stays in the user's.
    static func languageNote(_ languages: [String]) -> String? {
        guard languages.contains(where: { $0 != "en" }) else { return nil }
        let names = languages.map(LanguageName.english)
        guard names.count > 1 else {
            return "Its articles are in \(names[0]): write queries in \(names[0]), but answer in the user's language."
        }
        let list = names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        return "Its articles are in \(list): write queries in the language of the articles you want, and answer in the user's language."
    }

    func status(for arguments: ToolArguments, ledger: SourceLedger) -> String {
        let queries = Self.queries(arguments)
        guard !queries.isEmpty else { return "Searching \(libraryName)" }
        return "Searching \(libraryName) for " + queries.prefix(2).map { "“\($0)”" }.joined(separator: " and ")
    }

    static func queries(_ arguments: ToolArguments) -> [String] {
        let list = arguments.strings("queries") + arguments.strings("query")
        return Array(list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(3))
    }

    func run(_ arguments: ToolArguments, ledger: SourceLedger) async -> ToolOutcome {
        let queries = Self.queries(arguments)
        let reader = reader
        let names = archiveNames
        return await Task.detached(priority: .userInitiated) {
            Self.search(queries, reader: reader, archiveNames: names, ledger: ledger)
        }.value
    }

    static let perQueryLimit = 3

    nonisolated static func search(
        _ queries: [String], reader: LibraryReader, archiveNames: [String: String], ledger: SourceLedger
    ) -> ToolOutcome {
        var ledger = ledger
        guard !queries.isEmpty else {
            return ToolOutcome(text: "Write at least one keyword query, like {\"queries\": [\"solar eclipse\"]}.", ledger: ledger)
        }
        let searched = Set(ledger.queries.map { $0.lowercased() })
        let queries = queries.filter { !searched.contains($0.lowercased()) }
        guard !queries.isEmpty else {
            return ToolOutcome(
                text:
                    "You already searched for that, and its results are above. Answer from them, read one by its number, or try different keywords.",
                ledger: ledger)
        }
        for q in queries { ledger.noteQuery(q) }

        let perQuery = relevantHits(queries, reader: reader)
        // Round-robin over the queries so a two-part question gets results for both parts.
        let limit = queries.count == 1 ? 3 : 5
        var picked: [(hit: LibrarySearchHit, text: String, query: String, first: Bool)] = []
        var seen = Set<String>()
        var counts = Array(repeating: 0, count: queries.count)
        var rank = 0
        while picked.count < limit, perQuery.contains(where: { rank < $0.count }) {
            for (i, hits) in perQuery.enumerated() where rank < hits.count && counts[i] < perQueryLimit {
                guard picked.count < limit else { break }
                if seen.insert(hits[rank].hit.id).inserted {
                    picked.append((hits[rank].hit, hits[rank].text, queries[i], counts[i] == 0))
                    counts[i] += 1
                }
            }
            rank += 1
        }

        var blocks: [String] = []
        for (hit, full, query, first) in picked {
            // Each query's best article usually holds the answer, so it gets most of the room;
            // its passages match the query that found it, not the question's other parts.
            let passage = PassagePicker.pick(
                full, queries: [query], budget: first ? 900 : 500, leadBudget: first ? 350 : 200)
            guard !passage.isEmpty else { continue }
            let origin = archiveNames[hit.archiveID].map { " (\($0))" } ?? ""
            if let shown = ledger.sources.first(where: { $0.archiveID == hit.archiveID && $0.path == hit.path }),
                shown.passages.contains(passage)
            {
                blocks.append("[\(shown.id)] \(hit.title)\(origin): the same passage as above.")
                continue
            }
            let id = ledger.add(archiveID: hit.archiveID, path: hit.path, title: hit.title, passage: passage)
            blocks.append("[\(id)] \(hit.title)\(origin)\n\(passage)")
        }
        guard !blocks.isEmpty else {
            let asked = queries.map { "“\($0)”" }.joined(separator: ", ")
            return ToolOutcome(
                text:
                    "Nothing in the Library matched \(asked). Try different keywords, or tell the user the Library doesn't cover this.",
                ledger: ledger)
        }
        let footer =
            "Cite these by number, like [\(ledger.sources.last?.id ?? 1)], right after the sentence they support."
        return ToolOutcome(text: blocks.joined(separator: "\n\n") + "\n\n" + footer, ledger: ledger)
    }

    /// Each query's hits with their text, minus those whose title and opening barely mention
    /// the query: full-text search also returns articles that use a word once in passing, and
    /// every one shown costs the model a second or more to read.
    nonisolated static func relevantHits(
        _ queries: [String], reader: LibraryReader
    ) -> [[(hit: LibrarySearchHit, text: String)]] {
        // Searching an archive from two threads at once throws inside libzim, so only the
        // HTML-to-text conversion runs concurrently.
        let hits = queries.map { reader.find($0, limit: perQueryLimit + 3) }
        // A hit from My files comes with its passage; an article's page is read here.
        let pages = hits.flatMap { $0 }.map { hit -> (hit: LibrarySearchHit, own: String?, html: Data?) in
            if MyFilesIndex.owns(hit.archiveID) { return (hit, reader.ownText(hit) ?? "", nil) }
            return (hit, nil, reader.readHTML(archiveID: hit.archiveID, path: hit.path)?.html)
        }
        let slots = Slots<String>(count: pages.count, empty: "")
        DispatchQueue.concurrentPerform(iterations: pages.count) { i in
            let (hit, own, html) = pages[i]
            slots[i] =
                own ?? html.map { LibraryService.passageText(fromHTML: String(decoding: $0, as: UTF8.self)) } ?? hit.snippet ?? ""
        }
        var texts = slots.items[...]
        let found = hits.map { list in
            list.map { hit in (hit: hit, text: texts.popFirst() ?? "") }
        }
        return found.indices.map { i in
            let query = Set(TextMatch.terms(queries[i]))
            // A page with next to nothing past its title (a travel guide's stub) answers nothing.
            // An article the query names is about it, whatever its opening says. A passage from
            // My files was already checked against the query (`MyFilesIndex.hits`), and a short
            // note can be the answer.
            let relevant = found[i].filter {
                if MyFilesIndex.owns($0.hit.archiveID) { return !$0.text.isEmpty }
                return PassagePicker.substance($0.text) >= minSubstance
                    && ($0.hit.nameWords > 0 || isRelevant($0.hit.title, opening: String($0.text.prefix(400)), to: query))
            }
            let ranked = rank(
                relevant.map { (hit: $0.hit, opening: String($0.text.prefix(3000))) }, query: query)
            return onePerTitle(ranked.map { relevant[$0] })
        }
    }

    /// Characters of real paragraphs a page needs to be shown.
    static let minSubstance = 200

    /// The same article from two archives (WikiMed and Wikipedia's "Heat stroke", or a
    /// travel guide's) is shown once, in the place of the first, as the copy with more to say.
    nonisolated static func onePerTitle(
        _ hits: [(hit: LibrarySearchHit, text: String)]
    ) -> [(hit: LibrarySearchHit, text: String)] {
        var best: [String: (hit: LibrarySearchHit, text: String)] = [:]
        for hit in hits {
            let title = hit.hit.title.lowercased()
            if let kept = best[title], PassagePicker.substance(kept.text) >= PassagePicker.substance(hit.text) { continue }
            best[title] = hit
        }
        var shown = Set<String>()
        return hits.compactMap { hit in
            let title = hit.hit.title.lowercased()
            return shown.insert(title).inserted ? best[title] : nil
        }
    }

    /// The order to show a query's hits in, as indices: articles the query names, longest
    /// name first ("Sprained ankle" before "Sprain"); then by how much of the title is in the
    /// query ("Singapore" before "Singapore/Marina Bay"); then by how many of the query's
    /// terms the opening has; then as found.
    nonisolated static func rank(_ hits: [(hit: LibrarySearchHit, opening: String)], query: Set<String>) -> [Int] {
        let keys = hits.map { hit, opening in
            (
                named: hit.nameWords, title: titleMatch(hit.title, query),
                covered: query.intersection(TextMatch.terms(hit.title + "\n" + opening)).count
            )
        }
        return keys.indices.sorted { a, b in
            let (x, y) = (keys[a], keys[b])
            if x.named != y.named { return x.named > y.named }
            if x.title != y.title { return x.title > y.title }
            if x.covered != y.covered { return x.covered > y.covered }
            return a < b
        }
    }

    /// The share of a title's terms that are in the query.
    private nonisolated static func titleMatch(_ title: String, _ query: Set<String>) -> Double {
        let terms = Set(TextMatch.terms(title))
        return terms.isEmpty ? 0 : Double(terms.intersection(query).count) / Double(terms.count)
    }

    /// Whether an article is about the query: its title and opening hold half the query's
    /// terms ("Myocardial infarction", "…commonly known as a heart attack", for "heart attack
    /// symptoms"), or half its title's terms are in the query ("Emu" for "emu top running speed").
    nonisolated static func isRelevant(_ title: String, opening: String, to query: Set<String>) -> Bool {
        guard !query.isEmpty else { return true }
        let covered = query.intersection(TextMatch.terms(title + "\n" + opening)).count
        return covered * 2 >= query.count || titleMatch(title, query) >= 0.5
    }
}

/// Results filled in from concurrent work, one slot each.
private final class Slots<T>: @unchecked Sendable {
    private var values: [T]
    private let lock = NSLock()

    init(count: Int, empty: T) { values = Array(repeating: empty, count: count) }

    subscript(i: Int) -> T {
        get { lock.withLock { values[i] } }
        set { lock.withLock { values[i] = newValue } }
    }

    var items: [T] { lock.withLock { values } }
}

/// `read`: more of an article the model has already seen in search results, by its id.
struct LibraryReadTool: AgentTool {
    let reader: LibraryReader
    /// How big a picture the loaded model reads, or nil when it reads no images. With it, scanned
    /// pages of My files go to the model as pictures too (`ScannedPages`).
    var pageImages: ImageInputSpec? = nil
    /// Draws a page of a PDF in My files for the model; nil when it can't. Tests stand in for it.
    var drawPage: @Sendable (_ fileID: String, _ page: Int, _ spec: ImageInputSpec) -> EngineImage? = { fileID, page, spec in
        try? MyFiles.modelPageImage(fileID: fileID, page: page, spec: spec)
    }

    var spec: EngineToolSpec {
        EngineToolSpec(
            name: "read",
            description: "Read more of a search result whose passage doesn't answer the question.",
            parametersJSONSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "integer", "description": "The result's number"]
                ],
                "required": ["id"],
            ])
    }

    func status(for arguments: ToolArguments, ledger: SourceLedger) -> String {
        guard let source = Self.source(arguments, ledger: ledger) else { return "Reading" }
        return "Reading “\(source.title)”"
    }

    private static func source(_ arguments: ToolArguments, ledger: SourceLedger) -> Source? {
        if let id = arguments.int("id"), let s = ledger.source(id: id) { return s }
        if let title = arguments.string("title") ?? arguments.string("id"), let s = ledger.source(title: title) {
            return s
        }
        if let path = arguments.string("path") { return ledger.sources.first { $0.path == path } }
        return nil
    }

    func run(_ arguments: ToolArguments, ledger: SourceLedger) async -> ToolOutcome {
        guard let source = Self.source(arguments, ledger: ledger) else {
            let ids = ledger.sources.map { "[\($0.id)]" }.joined(separator: ", ")
            return ToolOutcome(
                text: ids.isEmpty
                    ? "Search first, then read a result by its number."
                    : "There's no such result. Read one of \(ids), or search again.",
                ledger: ledger)
        }
        let (reader, pageImages, drawPage) = (reader, pageImages, drawPage)
        return await Task.detached(priority: .userInitiated) {
            var ledger = ledger
            let passage: String
            var pictures: (pages: [Int], images: [EngineImage]) = ([], [])
            if MyFilesIndex.owns(source.archiveID) {
                let chunks = reader.myFiles?.readChunks(path: source.path) ?? []
                passage = Self.passage(fromText: chunks.map(\.text).joined(separator: "\n"), queries: ledger.queries, title: source.title)
                if let pageImages, let target = MyFilePath(source.path) {
                    pictures = Self.pictures(target: target, chunks: chunks, spec: pageImages, draw: drawPage)
                }
            } else {
                let html = reader.readHTML(archiveID: source.archiveID, path: source.path).map { String(decoding: $0.html, as: UTF8.self) }
                passage = Self.passage(fromHTML: html ?? "", queries: ledger.queries, title: source.title)
            }
            guard !passage.isEmpty else { return ToolOutcome(text: "That article is empty.", ledger: ledger) }
            ledger.add(archiveID: source.archiveID, path: source.path, title: source.title, passage: passage)
            let note = pictures.images.isEmpty ? "" : ScannedPages.note(pages: pictures.pages) + "\n"
            let text = "[\(source.id)] \(source.title)\n\(passage)\n\nCite these by number, like [\(source.id)], right after the sentence they support."
            return ToolOutcome(text: note + text, ledger: ledger, images: pictures.images)
        }.value
    }

    /// Pictures of the scanned pages of a read, as many as could be drawn, with their page numbers.
    nonisolated static func pictures(
        target: MyFilePath, chunks: [MyFileChunk], spec: ImageInputSpec,
        draw: (_ fileID: String, _ page: Int, _ spec: ImageInputSpec) -> EngineImage?
    ) -> (pages: [Int], images: [EngineImage]) {
        var drawn: (pages: [Int], images: [EngineImage]) = ([], [])
        for page in ScannedPages.pages(target: target, chunks: chunks, readsImages: true) {
            guard let image = draw(target.fileID, page, spec) else { continue }
            drawn.pages.append(page)
            drawn.images.append(image)
        }
        return drawn
    }

    /// What `read` shows of a page: its opening and the paragraphs that best match the latest
    /// queries and the title, from all of the page, so a passage deep in a book can be found.
    /// Reading is for more of the article, so long paragraphs keep more of their text: the first
    /// aid in a short article's opening ("Cooling with tap water may help pain…").
    static func passage(fromHTML html: String, queries: [String], title: String) -> String {
        passage(fromText: LibraryService.passageText(fromHTML: html), queries: queries, title: title)
    }

    /// `passage(fromHTML:)` for text already read: a passage of one of the user's files.
    static func passage(fromText text: String, queries: [String], title: String) -> String {
        PassagePicker.pick(text, queries: Array(queries.suffix(3)) + [title], budget: 2000, leadBudget: 400, window: 700)
    }
}

/// What the model sees of an article: its opening, then the paragraphs that best match the
/// queries, in article order, within a character budget.
enum PassagePicker {
    /// `window` caps what one long paragraph contributes. For a question about when something
    /// happened ("when did World War II end"), paragraphs and sentences with a year come first.
    static func pick(_ text: String, queries: [String], budget: Int, leadBudget: Int, window: Int = 320) -> String {
        if text.utf8.count > longText, text.count > longText {
            return pickLong(text, queries: queries, budget: budget, leadBudget: leadBudget, window: window)
        }
        var seen = Set<String>()
        let paragraphs = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 40 && !isBoilerplate($0) && seen.insert($0).inserted }
        guard !paragraphs.isEmpty else { return String(text.prefix(budget)) }
        return pick(
            paragraphs: paragraphs, considered: Array(paragraphs.indices), queries: queries, budget: budget,
            leadBudget: leadBudget, window: window)
    }

    /// Text longer than this (a whole book) is picked from in two steps: a quick look for the
    /// paragraphs with the queries' words, then the usual scoring of those.
    static let longText = 80_000
    /// How many paragraphs of a long text get scored.
    static let longTextCandidates = 400

    /// `pick` for a whole book: every paragraph is a candidate for the lead and for the cheap
    /// look, so a passage 3 MB in is found as readily as one at the start, but only the
    /// `longTextCandidates` paragraphs with most of the queries' words are scored.
    private static func pickLong(_ text: String, queries: [String], budget: Int, leadBudget: Int, window: Int) -> String {
        var seen = Set<String>()
        var paragraphs: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            for piece in chunks(line.trimmingCharacters(in: .whitespaces))
            where piece.count >= 40 && !isBoilerplate(piece) && seen.insert(piece).inserted {
                paragraphs.append(piece)
            }
        }
        guard !paragraphs.isEmpty else { return String(text.prefix(budget)) }
        return pick(
            paragraphs: paragraphs, considered: candidates(paragraphs, queries: queries, limit: longTextCandidates),
            queries: queries, budget: budget, leadBudget: leadBudget, window: window)
    }

    /// A paragraph of more than `size` × 2 characters cut after sentence ends into pieces of
    /// about `size`, so a book with few paragraph breaks still has passages to rank.
    static func chunks(_ paragraph: String, size: Int = 1500) -> [String] {
        guard paragraph.utf8.count > size * 2 else { return [paragraph] }
        var pieces: [String] = []
        var start = paragraph.startIndex
        var count = 0
        var i = paragraph.startIndex
        while i < paragraph.endIndex {
            let c = paragraph[i]
            let next = paragraph.index(after: i)
            count += 1
            let sentenceEnd =
                sentenceMarks.contains(c) || (fullStops.contains(c) && next < paragraph.endIndex && paragraph[next] == " ")
            if count >= size * 3 || (count >= size * 2 && c == " ") || (count >= size && sentenceEnd) {
                pieces.append(paragraph[start..<next].trimmingCharacters(in: .whitespaces))
                start = next
                count = 0
            }
            i = next
        }
        if start < paragraph.endIndex { pieces.append(paragraph[start...].trimmingCharacters(in: .whitespaces)) }
        return pieces
    }

    /// Sentence ends: these when a space follows, the Chinese and Japanese ones wherever they are.
    private static let fullStops: Set<Character> = [".", "!", "?"]
    private static let sentenceMarks: Set<Character> = ["。", "！", "？"]

    /// The paragraphs of a long text worth scoring, in text order: those with the most of the
    /// queries' terms by a quick test (the term anywhere in the lowercased paragraph), at most `limit`.
    static func candidates(_ paragraphs: [String], queries: [String], limit: Int) -> [Int] {
        let terms = Array(Set(queries.flatMap(TextMatch.terms)))
        guard !terms.isEmpty else { return [] }
        var found: [(index: Int, terms: Int)] = []
        for (i, paragraph) in paragraphs.enumerated() {
            let lower = paragraph.lowercased()
            let count = terms.reduce(0) { $0 + (lower.contains($1) ? 1 : 0) }
            if count > 0 { found.append((i, count)) }
        }
        let best = found.sorted { $0.terms != $1.terms ? $0.terms > $1.terms : $0.index < $1.index }.prefix(limit)
        return best.map(\.index).sorted()
    }

    /// The opening of `paragraphs` within `leadBudget`, then the best of the `considered` ones
    /// (indices in text order) by BM25 within `budget`.
    private static func pick(
        paragraphs: [String], considered: [Int], queries: [String], budget: Int, leadBudget: Int, window: Int
    ) -> String {
        var chosen: [Int: String] = [:]
        var used = 0
        var leadEnd = 0
        while leadEnd < paragraphs.count, used < leadBudget {
            let clipped = clip(paragraphs[leadEnd], to: leadBudget - used)
            if clipped.isEmpty { break }
            chosen[leadEnd] = clipped
            used += clipped.count
            leadEnd += 1
        }

        let query = Set(queries.flatMap(TextMatch.terms))
        var docs = [[String]](repeating: [], count: paragraphs.count)
        for i in considered { docs[i] = TextMatch.terms(paragraphs[i]) }
        let idf = TextMatch.idf(documents: considered.map { Set(docs[$0]) })
        let avg = Double(considered.reduce(0) { $0 + docs[$1].count }) / Double(max(considered.count, 1))
        let dated = asksWhen(queries)
        let ranked = considered.filter { $0 >= leadEnd }
            .map { i in
                let score = TextMatch.bm25(query: query, doc: docs[i], avgLength: avg, idf: idf)
                return (i, dated && hasYear(paragraphs[i]) ? score * 1.5 : score)
            }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
        for (i, _) in ranked where used < budget - 80 {
            let piece = bestWindow(paragraphs[i], query: query, idf: idf, dated: dated, limit: min(window, budget - used))
            guard !piece.isEmpty else { continue }
            chosen[i] = piece
            used += piece.count
        }

        var out = ""
        var last = -1
        for i in chosen.keys.sorted() {
            if !out.isEmpty { out += i == last + 1 ? "\n" : "\n…\n" }
            out += chosen[i] ?? ""
            last = i
        }
        return out
    }

    /// Whether a query asks when something happened: "when did World War II end", "Brexit date".
    static func asksWhen(_ queries: [String]) -> Bool {
        queries.contains { $0.range(of: #"(?i)\b(when|what year|which year|dates?|years?)\b"#, options: .regularExpression) != nil }
    }

    private static func hasYear(_ text: String) -> Bool {
        text.range(of: #"\b(1[0-9]{3}|20[0-9]{2})\b"#, options: .regularExpression) != nil
    }

    /// How much a page has to say: the length of its paragraphs that aren't boilerplate.
    static func substance(_ text: String) -> Int {
        text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 40 && !isBoilerplate($0) }
            .reduce(0) { $0 + $1.count }
    }

    /// Reference-list entries ("↑ Brewer, Bryan (1998)…", "^ …"), breadcrumb trails
    /// ("Travel topics > Space > Astronomy") and category footers: never what an answer needs.
    static func isBoilerplate(_ paragraph: String) -> Bool {
        if let first = paragraph.first, "↑^".contains(first) { return true }
        if boilerplatePrefixes.contains(where: paragraph.hasPrefix) { return true }
        if paragraph.contains("Retrieved "), paragraph.contains("Archived from") { return true }
        return paragraph.components(separatedBy: " > ").count >= 3 && !paragraph.contains(". ")
    }

    private static let boilerplatePrefixes = [
        "Hidden categories:", "Categories:", "Short description", "All Wikipedia articles", "All articles",
        "Articles with", "Wikipedia articles", "This page is issued from", "This page is based on",
    ]

    /// Whole sentences from the start of `paragraph`, at most `limit` characters (but at least one sentence
    /// when it fits in twice that).
    private static func clip(_ paragraph: String, to limit: Int) -> String {
        guard limit > 0 else { return "" }
        if paragraph.count <= limit { return paragraph }
        var out = ""
        for s in TextMatch.sentences(paragraph) {
            if out.count + s.count + 1 > limit {
                if out.isEmpty && s.count <= limit * 2 { return s }
                break
            }
            out += out.isEmpty ? s : " " + s
        }
        return out
    }

    /// The best-matching sentence of a long paragraph with its neighbours, within `limit`.
    private static func bestWindow(
        _ paragraph: String, query: Set<String>, idf: [String: Double], dated: Bool, limit: Int
    ) -> String {
        if paragraph.count <= limit { return paragraph }
        let sentences = TextMatch.sentences(paragraph)
        guard !sentences.isEmpty else { return String(paragraph.prefix(limit)) }
        let scores = sentences.map {
            TextMatch.coverage(of: query, in: Set(TextMatch.terms($0)), idf: idf) + (dated && hasYear($0) ? 0.3 : 0)
        }
        let best = scores.indices.max { scores[$0] < scores[$1] } ?? 0
        var lo = best
        var hi = best
        var length = sentences[best].count
        while true {
            let canGrowUp = hi + 1 < sentences.count && length + sentences[hi + 1].count + 1 <= limit
            let canGrowDown = lo > 0 && length + sentences[lo - 1].count + 1 <= limit
            if canGrowUp {
                hi += 1
                length += sentences[hi].count + 1
            } else if canGrowDown {
                lo -= 1
                length += sentences[lo].count + 1
            } else {
                break
            }
        }
        if length > limit * 2 { return "" }
        return sentences[lo...hi].joined(separator: " ")
    }
}
