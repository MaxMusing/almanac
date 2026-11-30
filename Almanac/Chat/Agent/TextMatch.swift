import Foundation

/// Cheap lexical matching, used to pick the passages a tool shows the model and to check
/// that a cited sentence is backed by its source. Terms are lowercased word stems without
/// stop words; numbers are kept whole ("1,114" → "1114").
enum TextMatch {
    static func terms(_ text: String) -> [String] {
        let joined = text.lowercased().replacingOccurrences(
            of: #"(?<=\d)[,\u{202F}](?=\d{3})"#, with: "", options: .regularExpression)
        return joined.components(separatedBy: CharacterSet.alphanumerics.inverted).compactMap { word in
            guard word.count > 1 || word.first?.isNumber == true, !stopWords.contains(word) else { return nil }
            return stem(word)
        }
    }

    /// A light suffix stripper. It only has to map a word and its common inflections to the
    /// same key on both sides of a comparison, not produce real stems.
    static func stem(_ word: String) -> String {
        guard word.count > 3, word.first?.isNumber == false else { return word }
        for (suffix, replacement, minLength) in suffixRules
        where word.hasSuffix(suffix) && word.count - suffix.count >= minLength {
            return String(word.dropLast(suffix.count)) + replacement
        }
        return word
    }

    private static let suffixRules: [(String, String, Int)] = [
        ("ational", "ate", 3), ("ization", "ize", 3), ("iveness", "ive", 3), ("fulness", "ful", 3),
        ("ies", "y", 2), ("sses", "ss", 2), ("ches", "ch", 2), ("shes", "sh", 2), ("xes", "x", 2),
        ("ingly", "", 3), ("edly", "", 3), ("ing", "", 3), ("ed", "", 3), ("ly", "", 4),
        ("ss", "ss", 2), ("us", "us", 2), ("is", "is", 2), ("s", "", 3),
    ]

    /// Rarity weights from a set of documents: words every document shares count for little.
    static func idf(documents: [Set<String>]) -> [String: Double] {
        var df: [String: Int] = [:]
        for doc in documents { for t in doc { df[t, default: 0] += 1 } }
        let n = Double(documents.count)
        return df.mapValues { log(1 + (n + 1) / (Double($0) + 0.5)) }
    }

    /// The share of `query` terms, weighted by rarity, that `text` contains.
    static func coverage(of query: Set<String>, in text: Set<String>, idf: [String: Double]) -> Double {
        let fallback = idf.values.max() ?? 1
        var total = 0.0
        var hit = 0.0
        for t in query {
            let w = (idf[t] ?? fallback) * (t.first?.isNumber == true ? 1.5 : 1)
            total += w
            if text.contains(t) { hit += w }
        }
        return total > 0 ? hit / total : 0
    }

    /// BM25 score of `doc` (as terms) for `query`, with `avgLength` the mean document length.
    static func bm25(query: Set<String>, doc: [String], avgLength: Double, idf: [String: Double]) -> Double {
        guard !doc.isEmpty else { return 0 }
        var tf: [String: Int] = [:]
        for t in doc where query.contains(t) { tf[t, default: 0] += 1 }
        let k1 = 1.2
        let b = 0.75
        let norm = k1 * (1 - b + b * Double(doc.count) / max(avgLength, 1))
        return tf.reduce(0) { sum, entry in
            let f = Double(entry.value)
            return sum + (idf[entry.key] ?? 1) * f * (k1 + 1) / (f + norm)
        }
    }

    /// Sentences, with abbreviations and decimals left intact by the system tokenizer.
    static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { s, _, _, _ in
            let trimmed = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { out.append(trimmed) }
        }
        return out
    }

    static let stopWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "nor", "of", "to", "in", "on", "for", "with", "at", "by", "from",
        "is", "are", "was", "were", "be", "been", "being", "am", "do", "does", "did", "done", "has", "have", "had",
        "having", "how", "what", "why", "when", "where", "which", "who", "whom", "whose", "can", "could", "should",
        "would", "will", "shall", "may", "might", "must", "i", "me", "my", "we", "our", "us", "you", "your", "he",
        "him", "his", "she", "her", "it", "its", "they", "them", "their", "this", "that", "these", "those",
        "there", "here", "about", "into", "onto", "over", "under", "than", "then", "also", "any", "some", "such",
        "so", "if", "as", "not", "no", "yes", "very", "more", "most", "much", "many", "other", "only", "own",
        "same", "too", "just", "each", "both", "all", "few", "up", "down", "out", "off", "again", "further",
        "once", "while", "during", "before", "after", "above", "below", "between", "through", "because",
        "until", "against", "among", "per", "via", "like", "well", "often", "usually", "generally", "typically",
        "around", "approximately", "roughly", "known", "called", "including", "include", "includes", "s", "t",
    ]
}
