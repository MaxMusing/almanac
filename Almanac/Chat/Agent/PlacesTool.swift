import Foundation

/// `places`: finds places on the offline map, by name ("Union Station") or by kind ("pharmacy"),
/// around the map's centre or a named place, and gives each a link the answer can carry
/// (`MapLink`). Registered only while map packs are installed. Distances are straight-line;
/// the map knows nothing about routes or opening hours, and the result says so.
struct PlacesTool: AgentTool {
    /// The installed packs' place indexes, as they were when the answer started.
    let indexes: [PlaceIndex]
    /// The map's centre, or the most detailed region's when the map hasn't been opened yet.
    let centre: (lon: Double, lat: Double)
    /// Packs are still being indexed, so some places can't be found yet.
    var indexing = false
    var locale: Locale = .current

    static let defaultLimit = 5
    static let maxLimit = 10

    var spec: EngineToolSpec {
        EngineToolSpec(
            name: "places",
            description:
                "Find places on the user's offline map, by name or by kind (pharmacy, hospital, fuel, groceries, shelter, drinking water, toilets, police, hotel, restaurant). Returns the nearest with straight-line distances and map links.",
            parametersJSONSchema: [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "A place name or a kind of place, e.g. \"pharmacy\""],
                    "near": ["type": "string", "description": "A town, street or place to look around. Default: the map's centre."],
                    "limit": ["type": "integer", "description": "How many, 1 to 10 (default 5)"],
                ],
                "required": ["query"],
            ])
    }

    struct Request: Equatable {
        var query: String
        var near: String?
        var limit: Int
    }

    static func request(_ arguments: ToolArguments) -> Request {
        let query = (arguments.string("query") ?? arguments.strings("queries").first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let near = arguments.string("near").flatMap { $0.isEmpty ? nil : $0 }
        let limit = min(max(arguments.int("limit") ?? defaultLimit, 1), maxLimit)
        return Request(query: String(query.prefix(100)), near: near.map { String($0.prefix(100)) }, limit: limit)
    }

    /// The category a query names outright ("pharmacy", "gas station"), not one it only starts.
    static func category(named query: String) -> PlaceCategory? {
        let q = PlaceSearch.normalized(query)
        return PlaceCategory.matching(query).first { $0.isNamed(by: q) }
    }

    func status(for arguments: ToolArguments, ledger: SourceLedger) -> String {
        let r = Self.request(arguments)
        let what = Self.category(named: r.query).map { $0.title.lowercased() } ?? "“\(r.query)”"
        if let near = r.near { return "Looking for \(what) near \(near)" }
        return "Looking for \(what) on the map"
    }

    func run(_ arguments: ToolArguments, ledger: SourceLedger) async -> ToolOutcome {
        let request = Self.request(arguments)
        let indexes = indexes
        let centre = centre
        let indexing = indexing
        let locale = locale
        let text = await Task.detached(priority: .userInitiated) {
            Self.answer(request, indexes: indexes, centre: centre, indexing: indexing, locale: locale)
        }.value
        return ToolOutcome(text: text, ledger: ledger)
    }

    // MARK: Finding

    static let rules =
        "Distances are straight-line, not by road. Don't give directions, opening hours or say whether a place is open: the map doesn't know. Put a place's link in your answer, as written, so the user can open it on the map."

    nonisolated static func answer(
        _ request: Request, indexes: [PlaceIndex], centre: (lon: Double, lat: Double), indexing: Bool, locale: Locale
    ) -> String {
        guard !request.query.isEmpty else { return "Give a place name or a kind of place, like {\"query\": \"pharmacy\"}." }
        guard !indexes.isEmpty else {
            return indexing
                ? "The map's places are still being indexed. Tell the user to try again in a few minutes."
                : "No map is installed, so places can't be looked up."
        }
        var anchor = MapAnchor(lon: centre.lon, lat: centre.lat, name: nil)
        if let near = request.near {
            guard let place = Gazetteer.search(near, near: centre, limit: 1, in: indexes).first else {
                return "“\(near)” isn't on the map. Try a bigger place nearby, or leave out near."
            }
            anchor = MapAnchor(lon: place.lon, lat: place.lat, name: place.name)
        }
        let category = category(named: request.query)
        let found: [MapPlace]
        if let category {
            found = Gazetteer.nearest(
                category: category.id, to: anchor.point, limit: request.limit, maxKm: MapNearby.maxKm, in: indexes
            ).map(\.place)
        } else {
            found = Gazetteer.search(request.query, near: anchor.point, limit: request.limit, in: indexes)
        }
        return format(found, query: request.query, category: category, anchor: anchor, indexing: indexing, locale: locale)
    }

    /// One line per place: its link, what it is, the town it's in and how far it is.
    static func format(
        _ places: [MapPlace], query: String, category: PlaceCategory?, anchor: MapAnchor, indexing: Bool, locale: Locale
    ) -> String {
        let around = anchor.name ?? "the map's centre"
        guard !places.isEmpty else {
            let what = category.map { "No \($0.title.lowercased())" } ?? "Nothing named “\(query)”"
            let within = category != nil ? " within \(Int(MapNearby.maxKm)) km of \(around)" : ""
            let note = indexing ? " Some of the map is still being indexed." : ""
            return "\(what) on the map\(within).\(note) Say so plainly; don't guess."
        }
        var header = "\(category?.title ?? "Places matching “\(query)”") nearest \(around)"
        if anchor.name == nil, let town = places.compactMap(\.near).first(where: { !$0.isEmpty }) {
            header += " (around \(town))"
        }
        var lines = [header + ":"]
        for (i, place) in places.enumerated() {
            let link = MapLink(lat: place.lat, lon: place.lon, name: place.name).markdown
            let distance = Format.distance(anchor.meters(to: place), locale: locale)
            lines.append("\(i + 1). \(link) · \(place.subtitle) · \(distance)")
        }
        if indexing { lines.append("Some of the map is still being indexed, so this may miss places.") }
        lines.append(rules)
        return lines.joined(separator: "\n")
    }
}
