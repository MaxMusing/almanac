import Foundation

/// A named place from a map pack's labels.
struct MapPlace: Identifiable, Hashable, Codable, Sendable {
    var name: String
    var kind: String
    var lon: Double
    var lat: Double
    var rank: Double
    var population: Int?

    var id: String { "\(name)|\(kind)|\(Int((lat * 100).rounded()))|\(Int((lon * 100).rounded()))" }

    var kindLabel: String {
        switch kind {
        case "country": return "Country"
        case "region": return "Province or state"
        case "locality": return (population ?? 0) >= 100_000 ? "City" : "Town"
        case "macrohood", "neighbourhood": return "Neighbourhood"
        case "ocean": return "Ocean"
        case "sea": return "Sea"
        case "lake": return "Lake"
        case "river": return "River"
        case "water": return "Water"
        default:
            let words = kind.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    /// Zoom to show the place at.
    var zoom: Double {
        switch kind {
        case "country": 4
        case "region": 5.5
        case "locality": (population ?? 0) >= 500_000 ? 10 : 12
        case "ocean", "sea": 4
        case "lake": 8
        case "macrohood", "neighbourhood": 14
        default: 16
        }
    }
}

/// A Library article with coordinates, shown as a pin.
struct ArticlePin: Identifiable, Hashable, Codable, Sendable {
    var archiveID: String
    var path: String
    var title: String
    var lat: Double
    var lon: Double
    var id: String { archiveID + "|" + path }
    var ref: ArticleRef { ArticleRef(archiveID: archiveID, path: path, title: title) }
}

extension String {
    /// Lowercased without accents, for matching "Montréal" with "montreal".
    var searchFolded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// Offline place search over the labels inside the installed map packs. Each pack is read
/// once in the background and cached.
@MainActor
final class Gazetteer: ObservableObject {
    @Published private(set) var indexing = false
    private var byPack: [String: [MapPlace]] = [:]
    private var inFlight = Set<String>()
    @Published private(set) var count = 0
    private var entries: [(folded: String, words: [Substring], place: MapPlace)] = []

    func index(packs: [MapPack], readers: [String: PMTilesReader]) {
        for id in byPack.keys where !packs.contains(where: { $0.id == id }) { byPack[id] = nil }
        rebuild()
        for pack in packs where byPack[pack.id] == nil && !inFlight.contains(pack.id) {
            guard let reader = readers[pack.id] else { continue }
            inFlight.insert(pack.id)
            indexing = true
            Task {
                let places = await Task.detached(priority: .utility) { Self.cachedOrBuilt(pack: pack, reader: reader) }.value
                inFlight.remove(pack.id)
                indexing = !inFlight.isEmpty
                setPlaces(places, forPack: pack.id)
            }
        }
    }

    func setPlaces(_ places: [MapPlace], forPack id: String) {
        byPack[id] = places
        rebuild()
    }

    func forget(packID: String) {
        byPack[packID] = nil
        rebuild()
    }

    private func rebuild() {
        // Region packs repeat the overview's big places; keep one of each.
        var seen = Set<String>()
        var out: [(String, [Substring], MapPlace)] = []
        for place in byPack.values.joined().sorted(by: { $0.rank > $1.rank }) {
            let key = "\(place.name)|\(place.kind)|\(Int(place.lat / 0.5))|\(Int(place.lon / 0.5))"
            guard seen.insert(key).inserted else { continue }
            let folded = place.name.searchFolded
            out.append((folded, folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }), place))
        }
        entries = out
        count = out.count
    }

    /// Best matches first: whole-name prefix, then word prefix, then anywhere; bigger and
    /// nearer places win ties.
    func search(_ query: String, near: (lon: Double, lat: Double)? = nil, limit: Int = 10) -> [MapPlace] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).searchFolded
        guard !q.isEmpty else { return [] }
        var scored: [(Double, MapPlace)] = []
        for e in entries {
            var score: Double
            if e.folded == q {
                score = 3000
            } else if e.folded.hasPrefix(q) {
                score = 2000
            } else if e.words.contains(where: { $0.hasPrefix(q) }) {
                score = 1000
            } else if q.count >= 3, e.folded.contains(q) {
                score = 0
            } else {
                continue
            }
            score += e.place.rank
            if let near {
                let d = hypot(e.place.lon - near.lon, e.place.lat - near.lat)
                score -= min(d, 60) * 4
            }
            scored.append((score, e.place))
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
    }

    // MARK: Building

    nonisolated private static func cachedOrBuilt(pack: MapPack, reader: PMTilesReader) -> [MapPlace] {
        let cache = AppPaths.cache.appendingPathComponent("places-\(pack.id)-\(pack.bytes).json")
        if let data = try? Data(contentsOf: cache), let places = try? JSONDecoder().decode([MapPlace].self, from: data) {
            return places
        }
        let places = build(pack: pack, reader: reader)
        if let data = try? JSONEncoder().encode(places) { try? data.write(to: cache, options: .atomic) }
        return places
    }

    /// Reads place and water labels at the most detailed zoom that stays under a few thousand
    /// tiles, and points of interest when the pack is small and street-level.
    nonisolated static func build(pack: MapPack, reader: PMTilesReader) -> [MapPlace] {
        func tiles(_ z: Int) -> Int {
            let r = PMTiles.tileRange(bbox: pack.bounds, z: z)
            return r.x.count * r.y.count
        }
        var placesZoom = min(pack.maxZoom, 12)
        while placesZoom > 0, tiles(placesZoom) > 8000 { placesZoom -= 1 }
        var scans: [(z: Int, layers: Set<String>)] = [(placesZoom, ["places", "water"])]
        if pack.maxZoom >= 14, tiles(14) <= 3000 { scans.append((14, ["pois"])) }

        var found: [String: MapPlace] = [:]
        for scan in scans {
            let r = PMTiles.tileRange(bbox: pack.bounds, z: scan.z)
            for x in r.x {
                for y in r.y {
                    autoreleasepool {
                        guard let data = reader.tile(z: scan.z, x: x, y: y) else { return }
                        for layer in VectorTile.decode(data, layers: scan.layers) {
                            for f in layer.features {
                                guard let place = place(from: f, layer: layer, z: scan.z, x: x, y: y) else { continue }
                                let key = "\(place.name)|\(place.kind)|\(Int(place.lat / 0.5))|\(Int(place.lon / 0.5))"
                                if let old = found[key], old.rank >= place.rank { continue }
                                found[key] = place
                            }
                        }
                    }
                }
            }
        }
        return Array(found.values)
    }

    nonisolated private static func place(
        from f: VectorTile.Feature, layer: VectorTile.Layer, z: Int, x: Int, y: Int
    ) -> MapPlace? {
        let name = (f.properties["name:en"]?.string ?? f.properties["name"]?.string ?? "")
            .trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let kind = f.properties["kind"]?.string ?? layer.name
        let point = f.type == .point ? f.anchor : f.center
        guard let point else { return nil }
        // Labels whose anchor is in a tile's buffer belong to the neighbour.
        guard point.x >= 0, point.y >= 0, point.x < layer.extent, point.y < layer.extent else { return nil }
        let ll = PMTiles.lonLat(z: z, x: Double(x) + point.x / layer.extent, y: Double(y) + point.y / layer.extent)
        let population = f.properties["population"]?.number.map { Int($0) }
        let rank: Double
        switch (layer.name, kind) {
        case ("places", "country"): rank = 1000
        case ("places", "region"): rank = 900
        case ("places", "locality"): rank = 100 + log10(Double(population ?? 0) + 1) * 50
        case ("places", "macrohood"): rank = 140
        case ("places", _): rank = 100
        case ("water", "ocean"), ("water", "sea"): rank = 600
        case ("water", _): rank = 200
        default: rank = ["aerodrome", "station", "university", "hospital", "stadium"].contains(kind) ? 90 : 40
        }
        if layer.name == "water", f.type == .line { return nil }
        return MapPlace(name: name, kind: kind, lon: ll.lon, lat: ll.lat, rank: rank, population: population)
    }
}

/// Library articles with coordinates, found by scanning each collection once and cached.
enum ArticlePins {
    static func load(reader: LibraryReader) async -> [ArticlePin] {
        await Task.detached(priority: .utility) {
            var out: [ArticlePin] = []
            for id in reader.archiveIDs {
                let cache = AppPaths.cache.appendingPathComponent("geo-\(id).json")
                if let data = try? Data(contentsOf: cache), let pins = try? JSONDecoder().decode([ArticlePin].self, from: data) {
                    out += pins
                    continue
                }
                guard let archive = reader.zim.archive(withID: id) else { continue }
                let pins = archive.geoArticlesScanning(atMost: 250_000).map {
                    ArticlePin(archiveID: id, path: $0.path, title: $0.title, lat: $0.latitude, lon: $0.longitude)
                }
                if let data = try? JSONEncoder().encode(pins) { try? data.write(to: cache, options: .atomic) }
                out += pins
            }
            return out
        }.value
    }
}
