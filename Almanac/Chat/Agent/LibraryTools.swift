import Foundation

/// `search`: the model's own keyword queries against every open archive. Each result comes
/// back with a short id, the article's opening and the paragraphs that best match.
struct LibrarySearchTool: AgentTool {
    let reader: LibraryReader
    /// "Wikipedia" when a Wikipedia archive is open, otherwise "your Library".
    let libraryName: String
    /// Display names by archive id, e.g. "WikiMed".
    let archiveNames: [String: String]

    var spec: EngineToolSpec {
        EngineToolSpec(
            name: "search",
            description:
                "Search the offline Library (\(libraryName) and more) by keywords. Call this before answering any question about facts (people, places, books, events, science, health, numbers, dates, how things work), even if you already know the answer. Not needed for greetings, small talk or writing help. Returns numbered articles with relevant passages.",
            parametersJSONSchema: [
                "type": "object",
                "properties": [
                    "queries": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description":
                            "1–3 short keyword queries you write yourself, e.g. [\"solar eclipse frequency\"]. Use names and key terms, not whole questions.",
                    ]
                ],
                "required": ["queries"],
            ])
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

        // Round-robin over the queries so a two-part question gets results for both parts.
        let perQuery = queries.map { reader.search($0, limit: perQueryLimit + 2) }
        let limit = queries.count == 1 ? 4 : 6
        var picked: [LibrarySearchHit] = []
        var seen = Set<String>()
        var counts = Array(repeating: 0, count: queries.count)
        var rank = 0
        while picked.count < limit, perQuery.contains(where: { rank < $0.count }) {
            for (i, hits) in perQuery.enumerated() where rank < hits.count && counts[i] < perQueryLimit {
                guard picked.count < limit else { break }
                if seen.insert(hits[rank].id).inserted {
                    picked.append(hits[rank])
                    counts[i] += 1
                }
            }
            rank += 1
        }

        var blocks: [String] = []
        for hit in picked {
            let full = reader.readPlain(archiveID: hit.archiveID, path: hit.path, maxChars: 80_000) ?? hit.snippet ?? ""
            let passage = PassagePicker.pick(full, queries: queries, budget: 900, leadBudget: 350)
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
            "Cite these by number, like [\(ledger.sources.last?.id ?? 1)], right after a sentence that uses them. To see more of an article, call read with its number."
        return ToolOutcome(text: blocks.joined(separator: "\n\n") + "\n\n" + footer, ledger: ledger)
    }
}

/// `read`: more of an article the model has already seen in search results, by its id.
struct LibraryReadTool: AgentTool {
    let reader: LibraryReader

    var spec: EngineToolSpec {
        EngineToolSpec(
            name: "read",
            description:
                "Read more of an article from your search results, when its passage doesn't answer the question.",
            parametersJSONSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "integer", "description": "The article's number from search results, e.g. 2"]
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
        let reader = reader
        return await Task.detached(priority: .userInitiated) {
            var ledger = ledger
            let full = reader.readPlain(archiveID: source.archiveID, path: source.path, maxChars: 80_000) ?? ""
            let passage = PassagePicker.pick(
                full, queries: Array(ledger.queries.suffix(3)) + [source.title], budget: 3500, leadBudget: 600)
            guard !passage.isEmpty else { return ToolOutcome(text: "That article is empty.", ledger: ledger) }
            ledger.add(archiveID: source.archiveID, path: source.path, title: source.title, passage: passage)
            return ToolOutcome(text: "[\(source.id)] \(source.title)\n\(passage)", ledger: ledger)
        }.value
    }
}

/// What the model sees of an article: its opening, then the paragraphs that best match the
/// queries, in article order, within a character budget.
enum PassagePicker {
    static func pick(_ text: String, queries: [String], budget: Int, leadBudget: Int) -> String {
        let paragraphs = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 40 }
        guard !paragraphs.isEmpty else { return String(text.prefix(budget)) }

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
        let docs = paragraphs.map(TextMatch.terms)
        let idf = TextMatch.idf(documents: docs.map(Set.init))
        let avg = Double(docs.reduce(0) { $0 + $1.count }) / Double(docs.count)
        let ranked = (leadEnd..<paragraphs.count)
            .map { ($0, TextMatch.bm25(query: query, doc: docs[$0], avgLength: avg, idf: idf)) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
        for (i, _) in ranked where used < budget - 80 {
            let piece = bestWindow(paragraphs[i], query: query, idf: idf, limit: min(600, budget - used))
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
    private static func bestWindow(_ paragraph: String, query: Set<String>, idf: [String: Double], limit: Int) -> String {
        if paragraph.count <= limit { return paragraph }
        let sentences = TextMatch.sentences(paragraph)
        guard !sentences.isEmpty else { return String(paragraph.prefix(limit)) }
        let scores = sentences.map { TextMatch.coverage(of: query, in: Set(TextMatch.terms($0)), idf: idf) }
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
