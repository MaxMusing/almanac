import Foundation
import NaturalLanguage

/// Checks that a cited sentence is backed by the passage the model was shown for that
/// source. It's deliberately lenient: it only rejects citations that clearly fail, judged by
/// rarity-weighted word overlap and, when that's low, the system's on-device sentence
/// embedding (part of macOS; no model ships with Almanac).
struct SupportCheck {
    struct Verdict: Codable, Sendable {
        /// Weighted share of the sentence's words found in the passage.
        var overlap: Double
        /// Cosine distance (0…2) to the closest passage sentence, when it was needed.
        var distance: Double?
        /// The passage sentence that best supports the claim, for the reader's highlight.
        var evidence: String
        var supported: Bool
        /// Years and figures in the sentence that the passage doesn't contain.
        var missingNumbers: [String] = []
    }

    /// Below this overlap the embedding decides; above it the citation stands.
    var overlapPass = 0.45
    /// Below this overlap, with no embedding available, the citation is dropped.
    var overlapFloor = 0.12
    /// With low overlap, a closest passage sentence farther than this is unsupported.
    var distanceFail = 0.85

    private let idf: [String: Double]
    private let embedding: NLEmbedding?
    /// Each cited archive's language ("de"): from the Library's file names when known, else
    /// recognised from the passages the model was shown.
    private let sourceLanguages: [String: String]
    /// The answer's language, recognised once from the whole answer: a single sentence is
    /// too short to tell reliably.
    private let answerLanguage: String?

    init(sources: [Source], archiveLanguages: [String: String] = [:], answer: String? = nil, useEmbedding: Bool = true) {
        let docs = sources.flatMap { $0.passages.flatMap(TextMatch.sentences) }.map { Set(TextMatch.terms($0)) }
        idf = TextMatch.idf(documents: docs)
        var languages: [String: String] = [:]
        for archive in Set(sources.map(\.archiveID)) {
            let sample = sources.filter { $0.archiveID == archive }.prefix(4).map { String($0.text.prefix(600)) }
            languages[archive] = archiveLanguages[archive] ?? Self.languageCode(of: sample.joined(separator: "\n"))
        }
        sourceLanguages = languages
        answerLanguage = answer.flatMap { Self.languageCode(of: AgentPrompt.historyText($0)) }
        // The embedding is for the language most sources are in; macOS has none for some
        // languages, and overlap decides alone then.
        let counts = Dictionary(sources.compactMap { languages[$0.archiveID] }.map { ($0, 1) }, uniquingKeysWith: +)
        let main = counts.max { $0.value < $1.value }?.key ?? "en"
        embedding = useEmbedding ? NLEmbedding.sentenceEmbedding(for: NLLanguage(rawValue: main)) : nil
    }

    /// Whether the answer is in another language than this source (an English question over a
    /// German Library). Only judged when the whole answer was given.
    func isCrossLanguage(_ source: Source) -> Bool {
        guard let answerLanguage, let sourceLanguage = sourceLanguages[source.archiveID] else { return false }
        return answerLanguage != sourceLanguage
    }

    /// "de", "zh" or "nb" for text the system recognises.
    static func languageCode(of text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue.split(separator: "-").first.map(String.init)
    }

    /// `alongside` are the other sources cited with this one for the same sentence ("[3][4]");
    /// together they only need to cover its figures.
    func verdict(claim: String, source: Source, alongside: [Source] = []) -> Verdict {
        let claimTerms = Set(TextMatch.terms(claim))
        let sentences = source.passages.flatMap(TextMatch.sentences)
        guard !sentences.isEmpty else { return Verdict(overlap: 0, evidence: "", supported: false) }
        let sourceTerms = Set(TextMatch.terms(source.text))
        let whole = TextMatch.coverage(of: claimTerms, in: sourceTerms, idf: idf)
        let scores = sentences.map { TextMatch.coverage(of: claimTerms, in: Set(TextMatch.terms($0)), idf: idf) }
        let ranked = sentences.indices.sorted { scores[$0] > scores[$1] }
        let evidence = sentences[ranked[0]]

        // A year or figure the sources don't have ("won in 2022" against an article saying
        // 2016) fails however many other words match. Short numbers are often spelled out.
        let groupTerms = alongside.reduce(sourceTerms) { $0.union(TextMatch.terms($1.text)) }
        let missing = claimTerms.filter { $0.count >= 3 && $0.allSatisfy(\.isNumber) && !groupTerms.contains($0) }
        if !missing.isEmpty {
            return Verdict(overlap: whole, evidence: evidence, supported: false, missingNumbers: missing.sorted())
        }
        // Too short to judge, e.g. "Yes [1]."
        guard claimTerms.count >= 2 else {
            return Verdict(overlap: 1, evidence: evidence, supported: true)
        }
        // An answer in another language than its sources (an English question over a German
        // Library) shares names and figures with them but few words, and the embeddings don't
        // compare across languages: only the figures above can fail it.
        if whole < overlapPass, isCrossLanguage(source) {
            return Verdict(overlap: whole, evidence: evidence, supported: true)
        }
        if whole >= overlapPass {
            return Verdict(overlap: whole, evidence: evidence, supported: true)
        }
        guard let embedding else {
            return Verdict(overlap: whole, evidence: evidence, supported: whole >= overlapFloor)
        }
        let candidates = ranked.prefix(4).map { sentences[$0] }
        let distances = candidates.map { embedding.distance(between: claim, and: $0, distanceType: .cosine) }
        let closest = distances.indices.min { distances[$0] < distances[$1] } ?? 0
        let distance = distances[closest]
        return Verdict(
            overlap: whole, distance: distance, evidence: candidates[closest],
            supported: distance <= distanceFail && whole > 0)
    }
}
