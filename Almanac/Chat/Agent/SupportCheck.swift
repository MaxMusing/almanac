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
    }

    /// Below this overlap the embedding decides; above it the citation stands.
    static let overlapPass = 0.34
    /// Below this overlap, with no embedding available, the citation is dropped.
    static let overlapFloor = 0.12
    /// With low overlap, a closest passage sentence farther than this is unsupported.
    static let distanceFail = 1.08

    private let idf: [String: Double]
    private let embedding: NLEmbedding?

    init(sources: [Source], useEmbedding: Bool = true) {
        let docs = sources.flatMap { $0.passages.flatMap(TextMatch.sentences) }.map { Set(TextMatch.terms($0)) }
        idf = TextMatch.idf(documents: docs)
        embedding = useEmbedding ? NLEmbedding.sentenceEmbedding(for: .english) : nil
    }

    func verdict(claim: String, source: Source) -> Verdict {
        let claimTerms = Set(TextMatch.terms(claim))
        let sentences = source.passages.flatMap(TextMatch.sentences)
        guard !sentences.isEmpty else { return Verdict(overlap: 0, evidence: "", supported: false) }
        // Too short to judge, e.g. "Yes [1]."
        guard claimTerms.count >= 2 else {
            return Verdict(overlap: 1, evidence: sentences[0], supported: true)
        }

        let whole = TextMatch.coverage(of: claimTerms, in: Set(TextMatch.terms(source.text)), idf: idf)
        let scores = sentences.map { TextMatch.coverage(of: claimTerms, in: Set(TextMatch.terms($0)), idf: idf) }
        let ranked = sentences.indices.sorted { scores[$0] > scores[$1] }
        let evidence = sentences[ranked[0]]

        if whole >= Self.overlapPass {
            return Verdict(overlap: whole, evidence: evidence, supported: true)
        }
        guard let embedding else {
            return Verdict(overlap: whole, evidence: evidence, supported: whole >= Self.overlapFloor)
        }
        let candidates = ranked.prefix(4).map { sentences[$0] }
        let distances = candidates.map { embedding.distance(between: claim, and: $0, distanceType: .cosine) }
        let closest = distances.indices.min { distances[$0] < distances[$1] } ?? 0
        let distance = distances[closest]
        return Verdict(
            overlap: whole, distance: distance, evidence: candidates[closest],
            supported: distance <= Self.distanceFail && whole > 0)
    }
}
