import Foundation

/// What the map's place card shows.
enum MapSelection: Equatable {
    case place(MapPlace)
    case article(ArticlePin)

    var name: String {
        switch self {
        case .place(let p): p.name
        case .article(let a): a.title
        }
    }

    var coordinate: (lon: Double, lat: Double) {
        switch self {
        case .place(let p): (p.lon, p.lat)
        case .article(let a): (a.lon, a.lat)
        }
    }
}

/// One row in the map's search panel: a place, a Library article pinned on the map, or a
/// category shortcut ("Pharmacies").
enum MapSearchResult: Identifiable, Equatable, Hashable {
    case place(MapPlace)
    case article(ArticlePin)
    case category(PlaceCategory)

    var id: String {
        switch self {
        case .place(let p): "p:" + p.id
        case .article(let a): "a:" + a.id
        case .category(let c): "c:" + c.id
        }
    }
}

/// Where a search was made from, for distances: the map's centre then, or a place ("Nearby"
/// on a place card).
struct MapAnchor: Equatable, Sendable {
    var lon: Double
    var lat: Double
    /// Nil for the map's centre.
    var name: String?

    var point: (lon: Double, lat: Double) { (lon, lat) }

    func meters(to place: MapPlace) -> Double { PlaceDistance.meters(from: point, toNearestPartOf: place) }

    func meters(to pin: ArticlePin) -> Double { PlaceDistance.meters(from: point, to: (pin.lon, pin.lat)) }

    /// "1.2 km from the map's centre", "350 m from Toronto General Hospital"; nil for the
    /// anchor itself, so a place never reads as "10 m" from itself.
    func distanceNote(to place: MapPlace, locale: Locale = .current) -> String? {
        let meters = meters(to: place)
        guard meters >= 25 else { return nil }
        return "\(Format.distance(meters, locale: locale)) from \(name ?? "the map's centre")"
    }
}

/// The nearest places of a category around an anchor: the list under the search field and
/// the pins on the map.
struct MapNearby: Equatable {
    var category: PlaceCategory
    var anchor: MapAnchor
    var places: [MapPlace] = []
    var loaded = false

    static let limit = 20
    static let maxKm = 50.0

    /// "Nearest to the map's centre", "Near Toronto General Hospital".
    var subtitle: String { anchor.name.map { "Near \($0)" } ?? "Nearest to the map's centre" }
}

/// What shows under the map's search field.
enum MapSearchPanel: Equatable {
    /// Just the field.
    case none
    /// Focused with nothing typed: category shortcuts and recent searches.
    case suggestions
    /// Typed: matching places and articles, or why there are none.
    case results
    /// A category's nearest places.
    case nearby

    static func of(query: String, focused: Bool, nearby: Bool, hasSuggestions: Bool) -> MapSearchPanel {
        if nearby { return .nearby }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .results }
        return focused && hasSuggestions ? .suggestions : .none
    }
}

/// A titled run of rows in the results panel.
struct MapResultSection: Identifiable, Equatable {
    var title: String
    var rows: [MapSearchResult]
    var id: String { title }

    /// Places grouped by type, the best result's group first (`PlaceSearch.grouped`), then the
    /// Library articles pinned on the map. Rows are in the order the arrow keys walk.
    static func sections(places: [MapPlace], articles: [ArticlePin]) -> [MapResultSection] {
        var out = PlaceSearch.grouped(places).map { MapResultSection(title: $0.group.title, rows: $0.places.map(MapSearchResult.place)) }
        if !articles.isEmpty { out.append(MapResultSection(title: "Library", rows: articles.map(MapSearchResult.article))) }
        return out
    }

    static func rows(_ sections: [MapResultSection]) -> [MapSearchResult] { sections.flatMap(\.rows) }
}

/// The last few places and categories chosen in map search, newest first, kept in UserDefaults.
/// The UI tour keeps its own in memory (`MapController`), so it never reads or writes these.
enum RecentMapSearches {
    static let key = "map.recents"
    static let limit = 8

    enum Entry: Codable, Equatable, Hashable {
        case place(MapPlace)
        case category(String)

        /// The same place chosen again from another pack, or a few metres off, counts once.
        func isSame(as other: Entry) -> Bool {
            switch (self, other) {
            case (.category(let a), .category(let b)):
                return a == b
            case (.place(let a), .place(let b)):
                return a.name.searchFolded == b.name.searchFolded && a.group == b.group
                    && PlaceDistance.gap(between: a, and: b) < PlaceSearch.sameRadius(a.group)
            default:
                return false
            }
        }

        var result: MapSearchResult? {
            switch self {
            case .place(let p): .place(p)
            case .category(let id): PlaceCategory.with(id: id).map(MapSearchResult.category)
            }
        }

        init?(_ result: MapSearchResult) {
            switch result {
            case .place(let p): self = .place(p)
            case .category(let c): self = .category(c.id)
            case .article: return nil
            }
        }
    }

    /// `entry` first, earlier copies of it dropped, at most `limit`.
    static func adding(_ entry: Entry, to list: [Entry]) -> [Entry] {
        Array(([entry] + list.filter { !$0.isSame(as: entry) }).prefix(limit))
    }

    static func load(from defaults: UserDefaults = .standard) -> [Entry] {
        guard let data = defaults.data(forKey: key), let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return Array(list.prefix(limit))
    }

    static func save(_ list: [Entry], to defaults: UserDefaults = .standard) {
        if list.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(Array(list.prefix(limit))) {
            defaults.set(data, forKey: key)
        }
    }
}

/// "Tell me about College Street in Toronto.": the question "Ask about this place" starts a
/// chat with.
enum MapQuestion {
    static func text(for selection: MapSelection) -> String {
        switch selection {
        case .place(let p):
            if let near = p.near, !near.isEmpty, near != p.name { return "Tell me about \(p.name) in \(near)." }
            return "Tell me about \(p.name)."
        case .article(let a):
            return "Tell me about \(a.title)."
        }
    }
}

/// Coordinates as the place card shows and copies them.
enum MapCoordinates {
    /// "43.6586° N, 79.3882° W"
    static func display(lat: Double, lon: Double) -> String {
        String(format: "%.4f° %@, %.4f° %@", abs(lat), lat >= 0 ? "N" : "S", abs(lon), lon >= 0 ? "E" : "W")
    }

    /// "43.65860, -79.38820": what maps and GPS units paste.
    static func copyable(lat: Double, lon: Double) -> String {
        String(format: "%.5f, %.5f", lat, lon)
    }
}

extension PlaceCategory {
    /// The order shortcuts are offered in: what people look for first when it matters.
    static let shortcutOrder = [
        "hospital", "pharmacy", "fuel", "groceries", "water", "shelter", "toilets", "emergency", "clinic", "lodging", "food",
    ]

    /// The categories worth a shortcut (`Gazetteer.available`), in `shortcutOrder`, at most `limit`.
    static func shortcuts(from available: [PlaceCategory], limit: Int = 8) -> [PlaceCategory] {
        let ids = Set(available.map(\.id))
        return Array(shortcutOrder.filter(ids.contains).compactMap(with(id:)).prefix(limit))
    }

    /// The colour family of the map's badges (`categories` in style.js) for this category,
    /// shared by its pins on the map and its icons in the panel.
    var tint: String {
        switch id {
        case "hospital", "clinic", "pharmacy": "medical"
        case "emergency", "shelter": "safety"
        case "water", "toilets": "water"
        case "groceries", "food": "food"
        case "lodging": "landmark"
        default: "transit"
        }
    }
}

/// A label clicked on the map, or a place in an answer's link, matched to the place index for
/// its details (what it is, the town it's in).
enum MapPlaceMatch {
    /// The same name within 2 km, nearest first.
    static func indexed(_ clicked: MapPlace, among found: [MapPlace]) -> MapPlace? {
        let name = PlaceSearch.normalized(clicked.name)
        return
            found
            .filter { PlaceSearch.normalized($0.name) == name && PlaceDistance.gap(between: $0, and: clicked) < 2000 }
            .min { PlaceDistance.gap(between: $0, and: clicked) < PlaceDistance.gap(between: $1, and: clicked) }
    }
}
