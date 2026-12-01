import Foundation

/// Turns the model's conversational queries ("how to do CPR on an adult steps") into what
/// libzim can find. Its full-text search needs every word of a query, and in a small archive
/// (WikiMed mini keeps only each article's opening) the article about the topic often lacks
/// the extra ones, so "first aid for burns" misses `Burn`. So besides the full query, search
/// also looks up the articles the query names and tries looser queries.
enum LibraryQuery {
    /// The query's words in order and as written ("CPR", "Parkinson's", "heat-stroke").
    static func tokens(_ query: String) -> [String] {
        let marks = CharacterSet(charactersIn: "'’-")
        return query.components(separatedBy: CharacterSet.alphanumerics.union(marks).inverted)
            .map { $0.trimmingCharacters(in: marks) }
            .filter { !$0.isEmpty }
    }

    /// The query's words without stop words.
    static func words(_ query: String) -> [String] { tokens(query).filter { !isStopWord($0) } }

    static func isStopWord(_ word: String) -> Bool {
        (word.count < 2 && word.first?.isNumber != true) || TextMatch.stopWords.contains(word.lowercased())
    }

    /// Words that frame a question rather than name its topic: "steps" in "CPR steps",
    /// "first aid" in "first aid for burns".
    static let filler: Set<String> = [
        "steps", "step", "guide", "guides", "guidelines", "guideline", "instructions", "instruction", "procedure",
        "procedures", "tips", "way", "ways", "method", "methods", "technique", "techniques", "treat", "treating",
        "treated", "treatment", "treatments", "home", "make", "making", "get", "getting", "use", "using", "best",
        "first", "aid", "basic", "basics", "overview", "facts", "fact", "information", "info", "explained", "explain",
        "meaning", "definition", "list", "examples", "example", "symptoms", "symptom", "signs", "sign", "cause",
        "causes", "prevent", "prevention", "date", "year", "years", "happen", "happened", "end", "ended", "start",
        "started", "begin", "began", "adult", "adults", "child", "children", "person", "someone", "people",
        "emergency", "safe", "safely", "need", "needs", "recommended", "recommendation", "recommendations", "stop",
        "stopping", "control", "fix", "help", "relieve", "relief", "cure", "manage", "handle", "remedy", "remedies",
        "heavy", "severe", "serious", "bad", "mild", "minor", "major", "small", "large", "quick", "quickly",
    ]

    static func isFiller(_ word: String) -> Bool { filler.contains(word.lowercased()) }

    /// The words that name the topic: `words` without filler, or all of them when only filler is left.
    static func keyWords(_ words: [String]) -> [String] {
        let key = words.filter { !isFiller($0) }
        return key.isEmpty ? words : key
    }

    /// Runs of two to five tokens that could be an article's title, longest first: "sprained
    /// ankle" in "treat sprained ankle", "Georgia on my mind". A run doesn't start or end with
    /// a stop word, and filler alone ("first aid") doesn't count.
    static func phrases(_ tokens: [String]) -> [String] {
        guard tokens.count > 1 else { return [] }
        var out: [String] = []
        for length in stride(from: min(tokens.count, 5), through: 2, by: -1) {
            for start in 0...(tokens.count - length) {
                let run = tokens[start..<start + length]
                guard let first = run.first, let last = run.last, !isStopWord(first), !isStopWord(last),
                    run.contains(where: { !isStopWord($0) && !isFiller($0) })
                else { continue }
                let phrase = run.joined(separator: " ")
                if !out.contains(phrase) { out.append(phrase) }
            }
        }
        return Array(out.prefix(16))
    }

    /// How many words of a name aren't stop words: how specific a match on it is.
    static func weight(ofName name: String) -> Int { words(name).count }

    /// Paths to try for a name: as typed, in sentence and title case, in capitals when it's a
    /// short acronym ("cpr"), each also with its last word singular ("Burns" → "Burn").
    static func nameVariants(_ name: String) -> [String] {
        let words = name.split(separator: " ").map(String.init)
        guard let first = words.first else { return [] }
        func capitalized(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst() }
        var forms = [
            [capitalized(first)] + words.dropFirst(),
            [capitalized(first.lowercased())] + words.dropFirst().map { $0.lowercased() },
            words.map(capitalized),
        ]
        if words.count == 1, first.count <= 5 { forms.append([first.uppercased()]) }
        var out: [String] = []
        for form in forms {
            for variant in [form, Array(form.dropLast()) + [singular(form[form.count - 1])]] {
                let path = variant.joined(separator: "_")
                if !out.contains(path) { out.append(path) }
            }
        }
        return out
    }

    /// An English plural made singular ("burns" → "burn", "injuries" → "injury", "emus" → "emu").
    /// Loose on purpose ("virus" → "viru"): it's only tried after the word as written.
    static func singular(_ word: String) -> String {
        let lower = word.lowercased()
        if lower.count > 4, lower.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        if lower.count > 4, ["ches", "shes", "xes", "sses"].contains(where: lower.hasSuffix) { return String(word.dropLast(2)) }
        if lower.count > 3, lower.hasSuffix("s"), !lower.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    /// The key words with how many articles full-text search finds for each, by lowercased
    /// word. A word no article has is tried singular, since search doesn't stem every plural
    /// ("emus").
    static func counted(_ keyWords: [String], count: (String) -> Int) -> (words: [String], counts: [String: Int]) {
        var words: [String] = []
        var counts: [String: Int] = [:]
        for word in keyWords {
            var (form, n) = (word, count(word))
            let one = singular(word)
            if n == 0, one != word, !isNumber(word) {
                let m = count(one)
                if m > 0 { (form, n) = (one, m) }
            }
            words.append(form)
            counts[form.lowercased()] = n
        }
        return (words, counts)
    }

    /// Key words to look up as article names, rarest first (the likeliest topic): "bleeding"
    /// and "cut" for "stop heavy bleeding from a cut". Not numbers, and not words too short
    /// or numeral-like to name a topic on their own ("II" would find a village called Ii).
    /// Words no article contains are skipped, unless nothing was counted (no full-text index).
    static func topics(_ words: [String], counts: [String: Int], limit: Int = 4) -> [String] {
        let counted = counts.values.contains { $0 > 0 }
        let named = words.filter { word in
            word.count > 2 && !isNumber(word) && !isRomanNumeral(word) && (!counted || counts[word.lowercased(), default: 0] > 0)
        }
        let ranked = named.enumerated().sorted { a, b in
            let (x, y) = (counts[a.element.lowercased(), default: 0], counts[b.element.lowercased(), default: 0])
            return x != y ? x < y : a.offset < b.offset
        }
        // A far commoner word is context, not the topic: "water" (3,297 articles) next to
        // "purification" (43); "bleeding" (791) next to "cut" (612) still counts.
        let rarest = ranked.first.map { counts[$0.element.lowercased(), default: 0] } ?? 0
        var out: [String] = []
        for (_, word) in ranked where !out.contains(where: { $0.lowercased() == word.lowercased() }) {
            if counted, counts[word.lowercased(), default: 0] > rarest * 4 { break }
            out.append(word)
        }
        return Array(out.prefix(limit))
    }

    /// "II", "XIV": a numeral as written in a name, not a topic.
    static func isRomanNumeral(_ word: String) -> Bool {
        word == word.uppercased() && word.range(of: "^[IVXLCDM]+$", options: .regularExpression) != nil
    }

    /// The key word the fewest articles contain, which is most likely the topic: "CPR", not
    /// "adult". `counts` are full-text match counts by lowercased word; numbers don't count.
    static func rarest(_ words: [String], counts: [String: Int]) -> String? {
        words.filter { !isNumber($0) && counts[$0.lowercased(), default: 0] > 0 }
            .min { counts[$0.lowercased(), default: 0] < counts[$1.lowercased(), default: 0] }
    }

    /// Looser full-text queries for when the whole query finds too little: the key words the
    /// archive has (libzim keeps stop words, so "how to do CPR" finds nothing where "CPR"
    /// finds the article), then the two rarest, then the rarest alone. `tokens` are the whole
    /// query's, so a query that is already just its key words isn't run twice.
    static func fallbacks(tokens: [String], keyWords: [String], counts: [String: Int]) -> [String] {
        let relaxed = keyWords.filter { !isNumber($0) && counts[$0.lowercased(), default: 0] > 0 }
        var out: [String] = []
        if !relaxed.isEmpty, relaxed != tokens { out.append(relaxed.joined(separator: " ")) }
        if relaxed.count > 2 {
            let rare = Set(relaxed.sorted { counts[$0.lowercased(), default: 0] < counts[$1.lowercased(), default: 0] }.prefix(2))
            out.append(relaxed.filter(rare.contains).joined(separator: " "))
        }
        if relaxed.count > 1, let rarest = rarest(relaxed, counts: counts) { out.append(rarest) }
        return out
    }

    private static func isNumber(_ word: String) -> Bool { word.allSatisfy(\.isNumber) }

    /// Each archive's hits, best first, merged so that every archive gets a fair share: Xapian
    /// scores are relative to their own archive, so a big archive with many weak matches
    /// (repair guides for "burns") would otherwise crowd out a small one with the article.
    /// Within a rank, articles found by name come first.
    static func merge(_ lists: [[LibrarySearchHit]], limit: Int) -> [LibrarySearchHit] {
        var out: [LibrarySearchHit] = []
        var seen = Set<String>()
        var rank = 0
        while out.count < limit, lists.contains(where: { rank < $0.count }) {
            let row = lists.compactMap { rank < $0.count ? $0[rank] : nil }
                .sorted { ($0.nameWords, $0.score) > ($1.nameWords, $1.score) }
            for hit in row where out.count < limit && seen.insert(hit.id).inserted { out.append(hit) }
            rank += 1
        }
        return out
    }
}
