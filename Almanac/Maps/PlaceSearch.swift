import Foundation

/// How typed text finds places in the place indexes, and how matches rank: pure logic, shared
/// by `PlaceIndex` (the query) and `Gazetteer` (ranking across packs).
enum PlaceSearch {
    /// A match from one pack's index, with what ranking needs beyond the place.
    struct Candidate: Sendable {
        var place: MapPlace
        /// The name and the other name, `normalized`.
        var folded: String
        var alt: String?
        /// False for points of interest with no name, listed under their category ("Toilets").
        var named = true
        /// Added to the score: a category's nearest places when the query names the category.
        var boost: Double = 0
    }

    /// Folded (no case or accents), apostrophes dropped ("St. Michael's" → "st michaels"), and
    /// every run of other characters that aren't letters or digits made one space.
    static func normalized(_ text: String) -> String {
        let folded = text.searchFolded
        var out = ""
        out.reserveCapacity(folded.count)
        var space = false
        for ch in folded {
            if ch == "'" || ch == "\u{2019}" || ch == "\u{02BC}" { continue }
            if ch.isLetter || ch.isNumber {
                if space, !out.isEmpty { out.append(" ") }
                space = false
                out.append(ch)
            } else {
                space = true
            }
        }
        return out
    }

    static func words(_ text: String) -> [String] {
        normalized(text).split(separator: " ").map(String.init)
    }

    /// An FTS5 query where every typed word starts a word of the name: `"queen"* "st"*`. Words
    /// are letters and digits only, so quoting them is enough.
    static func matchExpression(_ query: String) -> String? {
        let words = words(query).prefix(8)
        guard !words.isEmpty else { return nil }
        return words.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    /// What the full-text index holds for a name: the name and the other name, each also
    /// without apostrophes so "michaels" finds "Michael's".
    static func indexText(name: String, alt: String?) -> String {
        var parts = [name.searchFolded]
        if let alt { parts.append(alt.searchFolded) }
        let joined = parts.joined(separator: " ")
        let bare = normalized(joined)
        return bare == joined ? joined : joined + " " + bare
    }

    // MARK: Ranking

    /// The whole name typed, the start of the name, or the start of its words.
    /// All three `normalized`.
    static func textScore(folded: String, alt: String?, query: String) -> Double {
        if folded == query || alt == query { return 220 }
        if folded.hasPrefix(query) || alt?.hasPrefix(query) == true { return 200 }
        return 100
    }

    /// Text first, then importance; when there's a centre, farther places lose ground slowly
    /// (about 60 points at 2 km, 155 at 10 km, 340 at 100 km).
    static func score(_ c: Candidate, query: String, near: (lon: Double, lat: Double)?) -> Double {
        var score = textScore(folded: c.folded, alt: c.alt, query: query) + c.place.rank + c.boost
        if let near { score -= distancePenalty(km: PlaceDistance.meters(from: near, toNearestPartOf: c.place) / 1000) }
        return score
    }

    static func distancePenalty(km: Double) -> Double { 60 * log2(1 + km / 2) }

    /// The best `limit` matches, best first, one of each place: packs overlap (the world map and
    /// a region both have the same cities; two regions share a border), and one street or
    /// building can be mapped twice.
    static func ranked(_ candidates: [Candidate], query: String, near: (lon: Double, lat: Double)?, limit: Int) -> [MapPlace] {
        let q = normalized(query)
        let scored = candidates.map { (score: score($0, query: q, near: near), candidate: $0) }
            .sorted { a, b in a.score != b.score ? a.score > b.score : a.candidate.place.id < b.candidate.place.id }
        return distinct(scored.map(\.candidate), limit: limit)
    }

    /// Drops repeats of a place already kept: the same name in the same group within a distance
    /// that suits the group. Unnamed points are repeats only at the same spot.
    static func distinct(_ candidates: [Candidate], limit: Int) -> [MapPlace] {
        distinctCandidates(candidates, limit: limit).map(\.place)
    }

    static func distinctCandidates(_ candidates: [Candidate], limit: Int) -> [Candidate] {
        var kept: [Candidate] = []
        for c in candidates {
            guard kept.count < limit else { break }
            let radius = c.named ? sameRadius(c.place.group) : 5
            let repeated = kept.contains { k in
                k.place.group == c.place.group && k.named == c.named && k.folded == c.folded
                    && PlaceDistance.gap(between: k.place, and: c.place) < radius
            }
            if !repeated { kept.append(c) }
        }
        return kept
    }

    /// Metres within which two places of a group with one name are one place.
    static func sameRadius(_ group: MapPlace.Group) -> Double {
        switch group {
        case .place: 30_000
        case .water: 5_000
        case .street: 3_000
        case .poi: 300
        }
    }

    /// Results grouped by type, the group of the best result first; order within a group kept.
    static func grouped(_ places: [MapPlace]) -> [(group: MapPlace.Group, places: [MapPlace])] {
        var order: [MapPlace.Group] = []
        var byGroup: [MapPlace.Group: [MapPlace]] = [:]
        for place in places {
            if byGroup[place.group] == nil { order.append(place.group) }
            byGroup[place.group, default: []].append(place)
        }
        return order.map { ($0, byGroup[$0] ?? []) }
    }
}
