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
    /// The sources' language, when the system can tell.
    private let language: NLLanguage?

    init(sources: [Source], useEmbedding: Bool = true) {
        let docs = sources.flatMap { $0.passages.flatMap(TextMatch.sentences) }.map { Set(TextMatch.terms($0)) }
        idf = TextMatch.idf(documents: docs)
        let language = Self.language(of: sources.prefix(4).map { String($0.text.prefix(600)) }.joined(separator: "\n"))
        self.language = language
        // There's no on-device sentence embedding for some languages; overlap decides alone then.
        embedding = useEmbedding ? NLEmbedding.sentenceEmbedding(for: language ?? .english) : nil
    }

    /// Whether a claim is clearly in another language than the sources. The sources' language
    /// is the prior, so a short sentence in it isn't mistaken for another.
    func isOtherLanguage(_ claim: String) -> Bool {
        guard let language else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageHints = [language: 0.6]
        recognizer.processString(claim)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first else { return false }
        return best.key != language && best.value >= 0.8
    }

    static func language(of text: String) -> NLLanguage? {
        guard !text.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage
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
        if whole < overlapPass, isOtherLanguage(claim) {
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
