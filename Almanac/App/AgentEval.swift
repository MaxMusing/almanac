import AppKit
import Foundation

/// `--agent-eval <dir>` runs a fixed question set through the real chat pipeline and the
/// installed model, with the window hidden, and writes `results.json` and `results.md` to
/// `<dir>`. Pair with `ALMANAC_DATA_ROOT` (see Scripts/agent-eval.sh) so it never touches
/// real threads. `--eval-questions <file>` picks the set; `--only a,b` runs some of it.
@MainActor
enum AgentEval {
    struct Question: Codable {
        var id: String
        var kind: String
        var q: String
    }

    struct Chip: Codable {
        var index: Int
        var title: String
        var path: String
        var snippet: String?
        /// Answer sentences that cite this chip.
        var citedIn: [String]
        /// The text the model was given for this source.
        var passage: String
    }

    struct Result: Codable {
        var id: String
        var kind: String
        var question: String
        var searched: Bool
        var queries: [String]
        var reads: [String]
        var toolCalls: Int
        var firstTextSeconds: Double?
        var totalSeconds: Double
        var answer: String
        var rawAnswer: String
        var chips: [Chip]
        /// Markers in the raw answer whose number no tool result carried.
        var unknownMarkers: [Int]
        var droppedCitations: [String]
        var rejectedCalls: [String]
        var error: String?
        var steps: [AnswerTrace.ToolStep]
        var checks: [CitationResolver.Check]?
        var passes: [EngineUsage]?
        var nudges: [String]?
    }

    static var directory: URL? { UITour.path(after: "--agent-eval") }

    /// `--score-pairs <pairs.json>`: runs the support check over labelled (claim, passage)
    /// pairs, to compare it with other checkers, and writes `<pairs>.scored.json`.
    static var pairsFile: URL? { UITour.path(after: "--score-pairs") }

    struct Pair: Codable {
        var key: String
        var claim: String
        var passage: String
        var supported: Bool?
        var overlap: Double?
        var distance: Double?
        var milliseconds: Double?
        /// Verdicts at other thresholds, keyed "overlapPass/distanceFail".
        var grid: [String: Bool]?
    }

    /// `--resolve <results.json>`: resolves each saved raw answer again against a ledger rebuilt
    /// from its tool results, so a resolver change can be measured on the same model output.
    /// Writes `<results>.resolved.json`.
    static var resultsFile: URL? { UITour.path(after: "--resolve") }

    struct Resolved: Codable {
        var id: String
        var answer: String
        var chips: [String]
        var dropped: [String]
    }

    static func resolveResults(_ url: URL) {
        guard let data = try? Data(contentsOf: url), let results = try? JSONDecoder().decode([Result].self, from: data)
        else { return }
        let block = try! NSRegularExpression(pattern: #"(?m)^\[(\d+)\] (.+?)(?: \([^)\n]*\))?\n([\s\S]*?)(?=\n\n\[\d+\] |\n\nCite these|\z)"#)
        let out = results.map { r -> Resolved in
            var ledger = SourceLedger()
            for step in r.steps {
                let result = step.result.replacingOccurrences(
                    of: #"(?m)^\[\d+\] .*: the same passage as above\.\n*"#, with: "", options: .regularExpression)
                let text = result as NSString
                for m in block.matches(in: result, range: NSRange(location: 0, length: text.length)) {
                    let title = text.substring(with: m.range(at: 2))
                    ledger.add(archiveID: "eval", path: title, title: title, passage: text.substring(with: m.range(at: 3)))
                }
            }
            let resolution = CitationResolver.resolve(
                r.rawAnswer, ledger: ledger, check: SupportCheck(sources: ledger.sources))
            return Resolved(
                id: r.id, answer: resolution.text, chips: resolution.citations.map(\.title), dropped: resolution.dropped)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        try? encoder.encode(out).write(to: url.deletingPathExtension().appendingPathExtension("resolved.json"))
    }

    static func scorePairs(_ url: URL) {
        guard let data = try? Data(contentsOf: url), var pairs = try? JSONDecoder().decode([Pair].self, from: data)
        else { return }
        // Rarity weights come from every passage of the same answer, like the ledger's.
        let answer = { (p: Pair) in p.key.split(separator: ":").prefix(2).joined(separator: ":") }
        let groups = Dictionary(grouping: pairs.indices, by: { answer(pairs[$0]) })
        for (_, indices) in groups {
            let passages = Set(indices.map { pairs[$0].passage })
            let sources = passages.enumerated().map {
                Source(id: $0.offset + 1, archiveID: "eval", path: "\($0.offset)", title: "", passages: [$0.element])
            }
            let check = SupportCheck(sources: sources)
            for i in indices {
                let source = sources.first { $0.passages[0] == pairs[i].passage } ?? sources[0]
                let start = Date()
                let verdict = check.verdict(claim: pairs[i].claim, source: source)
                pairs[i].milliseconds = Date().timeIntervalSince(start) * 1000
                pairs[i].supported = verdict.supported
                pairs[i].overlap = verdict.overlap
                pairs[i].distance = verdict.distance
                var grid: [String: Bool] = [:]
                for pass in [0.34, 0.4, 0.45, 0.5, 0.55, 0.6, 0.7] {
                    for fail in [0.85, 0.9, 0.95, 1.0, 1.08] {
                        var tuned = check
                        tuned.overlapPass = pass
                        tuned.distanceFail = fail
                        grid["\(pass)/\(fail)"] = tuned.verdict(claim: pairs[i].claim, source: source).supported
                    }
                }
                pairs[i].grid = grid
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(pairs).write(to: url.appendingPathExtension("scored.json"))
    }

    static func run(app: AppState, dir: URL) async {
        hideWindows()
        UITour.log("agent-eval: loading model")
        app.prefs.prefs.onboardingComplete = true
        if let model = app.catalog.models.first(where: { app.installedDirectory(for: $0) != nil }) {
            app.prefs.prefs.activeModelID = model.id
        }
        let loadStart = Date()
        await app.warmEngine()
        UITour.log(String(format: "agent-eval: model loaded in %.1f s", Date().timeIntervalSince(loadStart)))
        hideWindows()
        guard app.chat.modelStatus.isReady else {
            UITour.log("agent-eval: model not ready (\(app.chat.modelStatus))")
            NSApp.terminate(nil)
            return
        }
        let questions = loadQuestions().filter { UITour.only.isEmpty || UITour.only.contains($0.id) }
        UITour.log("agent-eval: \(questions.count) questions, library \(app.library.openItems.map(\.id))")

        // The first generation compiles kernels; keep that out of the timings.
        let warmup = await ask(app, "Say OK.")
        UITour.log(
            String(format: "agent-eval: warm-up answer in %.1f s", warmup.totalSeconds)
                + " passes=\(warmup.passes?.map { "\($0.promptTokens)p/\($0.generatedTokens)g" } ?? [])")

        var results: [Result] = []
        for q in questions {
            let result = await ask(app, q.q, question: q)
            results.append(result)
            UITour.log(
                "\(q.id): searched=\(result.searched) queries=\(result.queries) first=\(result.firstTextSeconds.map { String(format: "%.1f", $0) } ?? "-")s total=\(String(format: "%.1f", result.totalSeconds))s chips=\(result.chips.map(\.title))"
            )
            write(results, to: dir)
        }
        UITour.log("done")
        // Quitting while a title is still generating crashes in MLX's teardown.
        try? await Task.sleep(for: .seconds(0.3))
        await app.chat.engineIdle()
        NSApp.terminate(nil)
    }

    /// Closing or ordering out the last window quits Almanac, so the window stays open but
    /// invisible and click-through.
    private static func hideWindows() {
        NSApp.setActivationPolicy(.accessory)
        NSApp.hide(nil)
        for window in NSApp.windows {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        }
    }

    private static func loadQuestions() -> [Question] {
        guard let url = UITour.path(after: "--eval-questions"),
            let data = try? Data(contentsOf: url),
            let questions = try? JSONDecoder().decode([Question].self, from: data)
        else { return [] }
        return questions
    }

    private static func ask(_ app: AppState, _ text: String, question: Question? = nil) async -> Result {
        let chat = app.chat
        chat.newChat()
        chat.send(text)
        let started = Date()
        while chat.isGenerating || Date().timeIntervalSince(started) < 0.5 {
            try? await Task.sleep(for: .milliseconds(200))
            if Date().timeIntervalSince(started) > 300 {
                chat.stop()
                break
            }
        }
        let trace = chat.lastTrace
        let answer = chat.messages.last { $0.role == .assistant }
        let content = answer?.content ?? ""
        let toolText = trace.steps.map(\.result).joined(separator: "\n\n")
        let known = Set(markers(in: toolText, linePrefixOnly: true))
        let chips = (answer?.citations ?? []).map { c in
            Chip(
                index: c.index, title: c.title, path: c.path, snippet: c.snippet,
                citedIn: sentences(in: content).filter { $0.contains("[\(c.index)]") },
                passage: passage(for: c.title, in: toolText))
        }
        return Result(
            id: question?.id ?? "warmup", kind: question?.kind ?? "", question: text,
            searched: trace.steps.contains { $0.name == "search" && !$0.forced },
            queries: trace.steps.filter { $0.name == "search" }.flatMap { queries(in: $0.arguments) },
            reads: trace.steps.filter { $0.name == "read" }.map(\.arguments),
            toolCalls: trace.steps.filter { !$0.forced }.count,
            firstTextSeconds: trace.firstTextAt, totalSeconds: trace.finishedAt ?? trace.elapsed,
            answer: content, rawAnswer: trace.rawText, chips: chips,
            unknownMarkers: Array(Set(markers(in: trace.rawText)).subtracting(known)).sorted(),
            droppedCitations: trace.droppedCitations, rejectedCalls: trace.rejectedCalls,
            error: chat.generationError, steps: trace.steps, checks: trace.citationChecks, passes: trace.passes,
            nudges: trace.nudges)
    }

    private static func queries(in json: String) -> [String] {
        guard let data = json.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        if let qs = obj["queries"] as? [String] { return qs }
        if let q = obj["query"] as? String { return [q] }
        return []
    }

    /// Numbers in `[n]` markers; with `linePrefixOnly`, only result headers like "[3] Title".
    static func markers(in text: String, linePrefixOnly: Bool = false) -> [Int] {
        let pattern = linePrefixOnly ? #"(?m)^\[(\d+)\]"# : #"\[(\d+)\]"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            Int(ns.substring(with: $0.range(at: 1)))
        }
    }

    private static func sentences(in text: String) -> [String] {
        var out: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s { out.append(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        return out
    }

    /// The block a tool result gave for the source with this title.
    private static func passage(for title: String, in toolText: String) -> String {
        let blocks = toolText.components(separatedBy: "\n\n[")
        for block in blocks {
            let firstLine = block.split(separator: "\n").first.map(String.init) ?? ""
            if firstLine.hasSuffix("] \(title)") || firstLine.contains("] \(title)") {
                return String(block.prefix(4000))
            }
        }
        return ""
    }

    private static func write(_ results: [Result], to dir: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(results) {
            try? data.write(to: dir.appendingPathComponent("results.json"))
        }
        var md = "| id | kind | searched | queries | first words | total | chips | unknown ids |\n"
        md += "|---|---|---|---|---|---|---|---|\n"
        for r in results {
            let queries = r.queries.map { "“\($0)”" }.joined(separator: ", ")
            let first = r.firstTextSeconds.map { String(format: "%.1f s", $0) } ?? "–"
            let chips = r.chips.map { "[\($0.index)] \($0.title)" }.joined(separator: ", ")
            let forced = r.steps.contains { $0.forced }
            let searched = forced ? (r.searched ? "app + model" : "app") : (r.searched ? "yes" : "no")
            md +=
                "| \(r.id) | \(r.kind) | \(searched) | \(queries) | \(first) | \(String(format: "%.1f s", r.totalSeconds)) | \(chips) | \(r.unknownMarkers.map(String.init).joined(separator: ", ")) |\n"
        }
        md += "\n"
        for r in results {
            md += "## \(r.id): \(r.question)\n\n"
            md += r.answer.split(separator: "\n").map { "> \($0)" }.joined(separator: "\n") + "\n\n"
            if let e = r.error { md += "Error: \(e)\n\n" }
        }
        try? md.write(to: dir.appendingPathComponent("results.md"), atomically: true, encoding: .utf8)
    }
}
