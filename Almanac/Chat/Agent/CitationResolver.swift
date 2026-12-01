import Foundation

/// Turns the model's inline markers into chips. Only sources the answer actually cites get a
/// chip, in order of first citation and renumbered 1…n. Markers for ids no tool returned are
/// removed, and so are markers whose sentence the cited passage clearly doesn't support. A
/// marker on a line that introduces a list ("The first aid steps are [1]:") cites the list:
/// when the line alone isn't supported, the marker moves to the items the source supports.
enum CitationResolver {
    struct Resolution {
        var text: String
        var citations: [Citation]
        /// Removed markers with the reason, e.g. "[7] unknown id".
        var dropped: [String]
        /// Every support check that ran, kept or not.
        var checks: [Check] = []
        /// Markers added to an answer that had none, e.g. "[2] Sprained ankle: Rest and ice help…".
        var added: [String] = []
    }

    struct Check: Codable, Sendable {
        var id: Int
        var title: String
        var claim: String
        var verdict: SupportCheck.Verdict
    }

    /// When an answer cites nothing although the model was shown sources (it forgot the
    /// markers, or every one failed), the sentences a source clearly supports get one: see
    /// `citingSupported`. A source the model misread (credited with a figure it lacks) isn't
    /// cited again this way.
    static func resolve(_ answer: String, ledger: SourceLedger, check: SupportCheck?) -> Resolution {
        let first = resolveMarkers(answer, ledger: ledger, check: check)
        guard first.citations.isEmpty, let check, !ledger.sources.isEmpty, !saysLibraryLacks(first.text),
            let cited = citingSupported(
                first.text, ledger: ledger, check: check, excluding: misreadSources(first.checks, check: check))
        else { return first }
        var second = resolveMarkers(cited.text, ledger: ledger, check: check)
        second.dropped = first.dropped + second.dropped
        second.checks = first.checks + second.checks
        second.added = cited.added
        return second
    }

    private static func resolveMarkers(_ answer: String, ledger: SourceLedger, check: SupportCheck?) -> Resolution {
        let text = normalizingMarkers(in: strippingSourceList(answer))
        var lines = text.components(separatedBy: "\n")
        var dropped: [String] = []
        var checks: [Check] = []
        var order: [Int] = []
        var evidence: [Int: String] = [:]
        // Markers moved from a list's lead-in to its items, by line.
        var moved: [Int: [Int]] = [:]
        var inCode = false

        // First pass: decide which markers stay.
        var keep: [[Bool]] = []
        for (index, line) in lines.enumerated() {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inCode.toggle() }
            let found = inCode ? [] : markers(in: line)
            // Markers written together, like "[3][4]", share one sentence.
            var group: [Int] = []
            for (i, m) in found.enumerated() {
                group.append(i > 0 && found[i - 1].range.upperBound == m.range.lowerBound ? group[i - 1] : i)
            }
            var flags: [Bool] = []
            for (i, m) in found.enumerated() {
                guard let source = ledger.source(id: m.id) else {
                    dropped.append("[\(m.id)] unknown id")
                    flags.append(false)
                    continue
                }
                if let check {
                    let claim = claim(for: m, in: line)
                    let alongside = found.indices.filter { $0 != i && group[$0] == group[i] }
                        .compactMap { ledger.source(id: found[$0].id) }
                    let verdict = check.verdict(claim: claim, source: source, alongside: alongside)
                    checks.append(Check(id: m.id, title: source.title, claim: claim, verdict: verdict))
                    if !verdict.supported, verdict.missingNumbers.isEmpty, isLeadIn(m, in: line) {
                        let items = listItems(after: index, in: lines).filter { !markers(in: lines[$0]).contains { $0.id == m.id } }
                        let backed = items.compactMap { item -> (line: Int, verdict: SupportCheck.Verdict)? in
                            let text = clean(lines[item])
                            let verdict = check.verdict(claim: text, source: source)
                            return supports(verdict, claim: text, source: source) ? (item, verdict) : nil
                        }
                        if let first = backed.first {
                            for (item, verdict) in backed {
                                moved[item, default: []].append(m.id)
                                checks.append(Check(id: m.id, title: source.title, claim: clean(lines[item]), verdict: verdict))
                            }
                            if evidence[m.id] == nil { evidence[m.id] = first.verdict.evidence }
                            if !order.contains(m.id) { order.append(m.id) }
                            flags.append(false)
                            continue
                        }
                    }
                    guard verdict.supported else {
                        dropped.append(
                            "[\(m.id)] \(source.title): unsupported (overlap \(String(format: "%.2f", verdict.overlap))"
                                + (verdict.distance.map { String(format: ", distance %.2f", $0) } ?? "")
                                + (verdict.missingNumbers.isEmpty
                                    ? "" : ", source lacks " + verdict.missingNumbers.joined(separator: ", ")) + ")")
                        flags.append(false)
                        continue
                    }
                    if evidence[m.id] == nil { evidence[m.id] = verdict.evidence }
                }
                if !order.contains(m.id) { order.append(m.id) }
                flags.append(true)
            }
            keep.append(flags)
        }

        // A source the answer credits with a figure it doesn't contain was misread, so its
        // other citations in the answer go too: a chip would vouch for a wrong answer. Unless
        // more of its citations are clearly backed than credit it with a wrong figure: a list
        // answer adds general knowledge ("Call 911") next to what the source says.
        let misread = misreadSources(checks, check: check)
        for id in order where misread.contains(id) {
            dropped.append("[\(id)] \(ledger.source(id: id)?.title ?? ""): other citations of a misread source")
        }
        order.removeAll { misread.contains($0) }

        // Second pass: rewrite markers with their new numbers.
        let renumber = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0 + 1) })
        inCode = false
        for (i, line) in lines.enumerated() {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inCode.toggle() }
            guard !inCode else { continue }
            let found = markers(in: line)
            let additions = (moved[i] ?? []).compactMap { renumber[$0] }
            guard !found.isEmpty || !additions.isEmpty else { continue }
            let out = NSMutableString(string: line)
            // Back to front so earlier ranges stay valid.
            for (m, kept) in zip(found, keep[i]).reversed() {
                if kept, let n = renumber[m.id] {
                    out.replaceCharacters(in: m.nsRange, with: "[\(n)]")
                    continue
                }
                var range = m.nsRange
                let next = range.upperBound < out.length ? out.substring(with: NSRange(location: range.upperBound, length: 1)) : ""
                if range.location > 0, out.substring(with: NSRange(location: range.location - 1, length: 1)) == " ",
                    next != "["
                {
                    range = NSRange(location: range.location - 1, length: range.length + 1)
                }
                out.replaceCharacters(in: range, with: "")
            }
            lines[i] = appending(additions, to: out as String)
                .replacingOccurrences(of: #"\[(\d{1,2})\](?:\[\1\])+"#, with: "[$1]", options: .regularExpression)
                .replacingOccurrences(of: #"(?<=\S) +(?=[.,;:!?](?:\s|$))"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?<=\S)  +"#, with: " ", options: .regularExpression)
        }

        let citations = order.compactMap { id -> Citation? in
            guard let s = ledger.source(id: id), let n = renumber[id] else { return nil }
            return Citation(
                id: UUID().uuidString, index: n, title: s.title, path: s.path, archiveID: s.archiveID,
                snippet: evidence[id] ?? s.passages.first.map(TextMatch.sentences)?.first)
        }
        return Resolution(
            text: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
            citations: citations, dropped: dropped, checks: checks)
    }

    /// Sources credited with a figure they don't contain at least as often as they clearly
    /// back a claim (word overlap at the pass mark).
    static func misreadSources(_ checks: [Check], check: SupportCheck?) -> Set<Int> {
        let pass = check?.overlapPass ?? 0.45
        var out = Set<Int>()
        for (id, own) in Dictionary(grouping: checks, by: \.id) {
            let wrong = own.filter { !$0.verdict.missingNumbers.isEmpty }.count
            let backed = own.filter { $0.verdict.supported && $0.verdict.overlap >= pass }.count
            if wrong > 0, wrong >= backed { out.insert(id) }
        }
        return out
    }

    /// Whether the answer says the Library didn't have it, so it's from general knowledge.
    static func saysLibraryLacks(_ text: String) -> Bool {
        let pattern =
            #"(?i)\b(library|search results?|results|sources?)\b[^.\n]{0,40}\b(doesn['’]t|does not|didn['’]t|did not|don['’]t|do not|has no|have no)\b[^.\n]{0,20}\b(cover|have|contain|include|mention|say|answer)|\b(couldn['’]t|could not|didn['’]t|did not)\b find\b[^.\n]{0,60}\b(library|results|sources?)\b|general (medical )?knowledge"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// The answer with a marker after each sentence or list item that a shown source clearly
    /// supports, for an answer that has none: at most `limit` markers, one per sentence, the
    /// articles the model read tried first. Never on headings, lead-ins or short phrases, and
    /// only on a full pass of the support check (enough word overlap, or close in meaning by
    /// the sentence embedding): not on the check's lenient answer without an embedding.
    /// Nil when nothing qualifies.
    static func citingSupported(
        _ text: String, ledger: SourceLedger, check: SupportCheck, excluding: Set<Int> = [], limit: Int = 4
    ) -> (text: String, added: [String])? {
        let sources = ledger.sources.filter { !excluding.contains($0.id) }.enumerated()
            .sorted { ($0.element.passages.count > 1 ? 0 : 1, $0.offset) < ($1.element.passages.count > 1 ? 0 : 1, $1.offset) }
            .map(\.element)
        var lines = text.components(separatedBy: "\n")
        var added: [String] = []
        var inCode = false
        for i in lines.indices {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inCode.toggle() }
            guard !inCode, added.count < limit, !trimmed.isEmpty, !"#|>".contains(trimmed.first ?? "#") else { continue }
            var line = lines[i]
            var from = 0
            for sentence in TextMatch.sentences(line) where added.count < limit {
                let start = line.index(line.startIndex, offsetBy: from)
                guard let range = line.range(of: sentence, range: start..<line.endIndex) else { continue }
                from = line.distance(from: line.startIndex, to: range.upperBound)
                let bare = clean(sentence).trimmingCharacters(in: CharacterSet(charactersIn: "*_ "))
                guard !bare.hasSuffix(":"), TextMatch.terms(bare).count >= 4 else { continue }
                let at = insertionPoint(in: line, sentence: range)
                // No space before the marker after Chinese or Japanese: "统一了六国[1]。"
                let gap = at > line.startIndex && line[line.index(before: at)].unicodeScalars.first.map(TextMatch.isUnspaced) == true ? "" : " "
                let offset = line.distance(from: line.startIndex, to: at) + gap.count
                for source in sources {
                    let candidate = String(line[..<at]) + gap + "[\(source.id)]" + String(line[at...])
                    let placed = markers(in: candidate).first { candidate.distance(from: candidate.startIndex, to: $0.range.lowerBound) == offset }
                    guard let marker = placed else { continue }
                    let claim = claim(for: marker, in: candidate)
                    let verdict = check.verdict(claim: claim, source: source)
                    guard verdict.supported, verdict.missingNumbers.isEmpty, verdict.overlap >= check.overlapPass || verdict.distance != nil
                    else { continue }
                    line = candidate
                    from += (gap + "[\(source.id)]").count
                    added.append("[\(source.id)] \(source.title): \(claim)")
                    break
                }
            }
            lines[i] = line
        }
        return added.isEmpty ? nil : (lines.joined(separator: "\n"), added)
    }

    /// Where a marker goes in a sentence: before its closing full stop (and bold), else at its end.
    private static func insertionPoint(in line: String, sentence: Range<String.Index>) -> String.Index {
        let text = line[sentence]
        if let stop = text.range(of: #"[.!?。！？](?:\*\*|__)?$"#, options: .regularExpression) { return stop.lowerBound }
        return sentence.upperBound
    }

    /// Whether a marker ends a line that introduces a list: "Here are the steps [1]:" or
    /// "**Major symptoms include [1]:**".
    static func isLeadIn(_ marker: Marker, in line: String) -> Bool {
        let after = line[marker.range.upperBound...].replacingOccurrences(of: #"\[\d{1,2}\]|[*_\s]"#, with: "", options: .regularExpression)
        let before = line[..<marker.range.lowerBound].replacingOccurrences(of: #"[*_\s]+$"#, with: "", options: .regularExpression)
        return after == ":" || (after.isEmpty && before.hasSuffix(":"))
    }

    /// The lines of the list that follows line `index`: its items and their nested lines, up
    /// to the first line of prose.
    static func listItems(after index: Int, in lines: [String]) -> [Int] {
        var items: [Int] = []
        var i = index + 1
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                i += 1
                continue
            }
            let isItem = trimmed.range(of: #"^(?:[-*+•]|\d+[.)])\s+"#, options: .regularExpression) != nil
            guard isItem || (line.first?.isWhitespace == true && !items.isEmpty) else { break }
            items.append(i)
            i += 1
        }
        return items
    }

    /// A list item backs a moved citation like a sentence would, except that a one- or
    /// two-word item ("Headache") can't pass as too short to judge: its words must be in the source.
    private static func supports(_ verdict: SupportCheck.Verdict, claim: String, source: Source) -> Bool {
        guard verdict.supported, verdict.missingNumbers.isEmpty else { return false }
        let terms = Set(TextMatch.terms(claim))
        guard terms.count < 3 else { return true }
        return !terms.isEmpty && terms.isSubset(of: Set(TextMatch.terms(source.text)))
    }

    /// `line` with markers for `ids` at its end, before a closing full stop: "… swelling [1]."
    private static func appending(_ ids: [Int], to line: String) -> String {
        let new = ids.filter { !line.contains("[\($0)]") }.map { "[\($0)]" }.joined()
        guard !new.isEmpty else { return line }
        let trimmed = line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        if let stop = trimmed.range(of: #"[.!?](?:\*\*|__)?$"#, options: .regularExpression) {
            return String(trimmed[..<stop.lowerBound]) + " " + new + String(trimmed[stop.lowerBound...])
        }
        return trimmed + " " + new
    }

    struct Marker {
        var id: Int
        var range: Range<String.Index>
        var nsRange: NSRange
    }

    private static let markerPattern = try! NSRegularExpression(pattern: #"\[(\d{1,2})\]"#)

    static func markers(in line: String) -> [Marker] {
        let ns = line as NSString
        return markerPattern.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let range = Range(m.range, in: line), let id = Int(ns.substring(with: m.range(at: 1))) else {
                return nil
            }
            return Marker(id: id, range: range, nsRange: m.range)
        }
    }

    /// The sentence a marker belongs to: from the previous sentence end (or the line start) up to
    /// the marker. A marker placed just after a full stop cites the sentence before it. A table
    /// row is cited as a whole.
    static func claim(for marker: Marker, in line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { return clean(line) }
        var end = marker.range.lowerBound
        // Skip back over other markers in the same group and the space or full stop before them.
        while true {
            let before = line[..<end]
            if let m = before.range(of: #"\[\d{1,2}\]\s*$"#, options: .regularExpression) {
                end = m.lowerBound
                continue
            }
            if let m = before.range(of: #"[.!?]\s*$"#, options: .regularExpression) {
                end = m.lowerBound
            }
            break
        }
        let head = String(line[..<end])
        let ns = head as NSString
        let start =
            sentenceBoundary.matches(in: head, range: NSRange(location: 0, length: ns.length)).last
            .map { $0.range.upperBound } ?? 0
        return clean(ns.substring(from: start))
    }

    /// A sentence end (a full stop after a lowercase letter or digit, so "Lyndon B. Johnson" and
    /// "U.S." stay whole) or an earlier citation marker.
    private static let sentenceBoundary = try! NSRegularExpression(
        pattern: #"(?:(?<=[\p{Ll}\d)\]"”*])[.!?]|\[\d{1,2}\][,;:]?)\s+(?=\S)"#)

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\[\d{1,2}\]|\*\*|__|`|^\s*(?:[-*+]|\d+[.)]|#{1,6})\s+|\|"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Rewrites the citation styles small models drift into as plain `[n]` markers:
    /// `[1, 2]`, `[1-3]`, `[^1]`, `【1】`, `[source 1]`, `[1†L5]`.
    static func normalizingMarkers(in text: String) -> String {
        var s = text
        let simple: [(String, String)] = [
            (#"【(\d{1,2})(?:†[^】]*)?】"#, "[$1]"),
            (#"\[\^(\d{1,2})\]"#, "[$1]"),
            (#"\[(\d{1,2})†[^\]]*\]"#, "[$1]"),
            (#"(?i)\[(?:source|ref|reference|result|id)\s*#?:?\s*(\d{1,2})\]"#, "[$1]"),
        ]
        for (pattern, template) in simple {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        s = replacing(#"\[(\d{1,2})\s*[-–]\s*(\d{1,2})\]"#, in: s) { groups in
            guard let a = Int(groups[1]), let b = Int(groups[2]), a < b, b - a <= 5 else { return nil }
            return (a...b).map { "[\($0)]" }.joined()
        }
        s = replacing(#"\[(\d{1,2}(?:\s*[,;]\s*\d{1,2})+)\]"#, in: s) { groups in
            groups[1].split(whereSeparator: { $0 == "," || $0 == ";" })
                .map { "[\($0.trimmingCharacters(in: .whitespaces))]" }.joined()
        }
        // "[1] [2]" → "[1][2]"
        s = s.replacingOccurrences(of: #"(\[\d{1,2}\]) +(?=\[\d{1,2}\])"#, with: "$1", options: .regularExpression)
        return s
    }

    private static func replacing(_ pattern: String, in text: String, with make: ([String]) -> String?) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let groups = (0..<m.numberOfRanges).map { ns.substring(with: m.range(at: $0)) }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += make(groups) ?? groups[0]
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// Small models sometimes append their own source list; the chips already show it.
    static func strippingSourceList(_ text: String) -> String {
        let pattern = #"\n+[ \t]*(?:#{1,4}[ \t]*)?[*_]{0,2}(?:Sources|References|Citations)[*_]{0,2}[ \t]*(?::|\n)[\s\S]*$"#
        return text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
    }
}
