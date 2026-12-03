import Foundation
import GRDB

/// Builds a map pack's `PlaceIndex` from its tiles, in the background and resumably.
///
/// What the Protomaps build holds and at which zoom decides the plan (docs/MAINTAINING.md, Maps):
/// places are complete at z12; streets, rivers, lake labels and islands at z14; points of
/// interest only at z15, so a z14 tile that has any has its four z15 children read for them.
/// Overview packs give places and water only. Tiles are walked through the pack's directory,
/// so only tiles it has are read, and repeats (ocean, forest) are skipped.
///
/// Work goes to `<pack id>.building.sqlite` (raw places and street pieces, plus where the scan
/// is), committed every batch of tiles, so a build stopped by quitting, a removed pack or a
/// crash carries on where it left off. The last step merges street pieces, names the nearest
/// town for each row and writes the index, best first, to `<pack id>.sqlite`.
enum PlaceIndexBuilder {
    struct Pass: Equatable, Sendable {
        var zoom: Int
        var layers: Set<String>
        /// Read points of interest from the z+1 children of tiles that have any.
        var childPOIs = false
    }

    struct Options: Sendable {
        /// Tiles per commit.
        var batch = 256
        /// Checked between batches; true stops the build where it is (it resumes next time).
        var shouldStop: @Sendable () -> Bool = { Task.isCancelled }
        /// 0…1, after each batch.
        var progress: @Sendable (Double) -> Void = { _ in }
    }

    /// Overview packs are read at the most detailed zoom with no more tiles than this.
    static let overviewTiles = 8000
    /// Region packs drop a zoom when a pass would cover more tiles than this.
    static let maxTiles = 16_000_000
    /// Properties read from features; Protomaps labels carry dozens more `name:xx`.
    static let properties: Set<String> = ["name", "name:en", "kind", "kind_detail", "population"]

    // MARK: Plan

    static func plan(for pack: MapPack) -> [Pass] {
        func tiles(_ z: Int) -> Int {
            let r = PMTiles.tileRange(bbox: pack.bounds, z: z)
            return r.x.count * r.y.count
        }
        let top = min(pack.maxZoom, 14)
        if pack.isOverview {
            var z = min(pack.maxZoom, 12)
            while z > pack.minZoom, tiles(z) > overviewTiles { z -= 1 }
            return [Pass(zoom: z, layers: ["places", "water", "earth"])]
        }
        if top <= 12 {
            var z = top
            while z > pack.minZoom, tiles(z) > maxTiles { z -= 1 }
            return [Pass(zoom: z, layers: ["places", "earth", "water", "roads", "pois"])]
        }
        var placesZoom = 12
        while placesZoom > pack.minZoom, tiles(placesZoom) > maxTiles { placesZoom -= 1 }
        var detail = top
        while detail > 12, tiles(detail) > maxTiles { detail -= 1 }
        return [
            Pass(zoom: max(placesZoom, pack.minZoom), layers: ["places"]),
            Pass(zoom: detail, layers: ["roads", "water", "pois", "earth"], childPOIs: detail == 14 && pack.maxZoom >= 15),
        ]
    }

    // MARK: Building

    /// The pack's index: the one on disk when it's current, otherwise built (or resumed) now.
    /// Nil when stopped, or when the pack can't be indexed.
    static func openOrBuild(pack: MapPack, reader: PMTilesReader, folder: URL, options: Options = Options()) -> PlaceIndex? {
        guard PlaceIndex.isSafe(packID: pack.id) else { return nil }
        if let index = PlaceIndex.open(packID: pack.id, bytes: pack.bytes, in: folder) { return index }
        let start = Date()
        do {
            guard try build(pack: pack, reader: reader, folder: folder, options: options) else { return nil }
        } catch {
            NSLog("Almanac places: indexing %@ failed: %@", pack.id, String(describing: error))
            PlaceIndex.remove(packID: pack.id, in: folder)
            return nil
        }
        let index = PlaceIndex.open(packID: pack.id, bytes: pack.bytes, in: folder)
        NSLog(
            "MAP-INDEX-TIMING built %@ (%lld bytes): %.1f s, %ld places", pack.id, pack.bytes, Date().timeIntervalSince(start),
            index?.count ?? 0)
        return index
    }

    /// Scans what's left of the plan and writes the index. False when stopped.
    private static func build(pack: MapPack, reader: PMTilesReader, folder: URL, options: Options) throws -> Bool {
        let url = folder.appendingPathComponent("\(pack.id).building.sqlite")
        let queue = try staging(url, pack: pack)
        let passes = plan(for: pack)
        var state = try queue.read { db in try State(db) }
        let spans = passes.map { span(of: $0, reader: reader) }
        let total = max(1, spans.reduce(0) { $0 + $1.count })

        while state.pass < passes.count {
            let pass = passes[state.pass]
            let ids = PMTiles.firstTileID(z: pass.zoom)..<PMTiles.firstTileID(z: pass.zoom + 1)
            var cursor = max(state.cursor, ids.lowerBound)
            while true {
                if options.shouldStop() {
                    try? queue.close()
                    return false
                }
                // A run of repeated tiles can end past the zoom's last ID.
                guard cursor < ids.upperBound else { break }
                let entries = reader.entries(in: cursor..<ids.upperBound, limit: options.batch)
                guard let last = entries.last else { break }
                var found = Found()
                for entry in entries {
                    // Runs repeat one tile (open sea, forest); a clustered pack stores each new
                    // tile after the last, so one stored earlier is a repeat too.
                    guard entry.runLength == 1, !reader.header.clustered || entry.offset >= state.highWater else { continue }
                    state.highWater = max(state.highWater, entry.offset + UInt64(entry.length))
                    guard let data = reader.tile(at: entry) else { continue }
                    let (z, x, y) = PMTiles.tile(id: entry.tileID)
                    read(data, pass: pass, z: z, x: x, y: y, reader: reader, into: &found)
                }
                cursor = max(cursor, last.tileID + UInt64(max(last.runLength, 1)))
                state.cursor = cursor
                try queue.write { db in
                    try found.save(db)
                    try state.save(db)
                }
                let done = spans[..<state.pass].reduce(0) { $0 + $1.count } + spans[state.pass].done(at: last.offset)
                options.progress(min(0.95, 0.95 * Double(done) / Double(total)))
            }
            state = State(pass: state.pass + 1)
            try queue.write { db in try state.save(db) }
        }
        if options.shouldStop() {
            try? queue.close()
            return false
        }
        try finish(queue, pack: pack, folder: folder)
        options.progress(1)
        return true
    }

    /// The build's working file, made fresh unless it's for this pack and schema.
    private static func staging(_ url: URL, pack: MapPack) throws -> DatabaseQueue {
        func open() throws -> DatabaseQueue {
            var config = Configuration()
            config.label = "places-build-\(pack.id)"
            config.prepareDatabase { db in
                _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
                try db.execute(sql: "PRAGMA synchronous = NORMAL")
            }
            return try DatabaseQueue(path: url.path, configuration: config)
        }
        let key = "\(PlaceIndex.schemaVersion)|\(pack.id)|\(pack.bytes)"
        if let queue = try? open(),
            let stored = try? queue.read({ db in try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'build'") }),
            stored == key
        {
            return queue
        }
        for name in PlaceIndex.buildFiles(pack.id) {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent(name))
        }
        let queue = try open()
        try queue.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    CREATE TABLE item (
                        key TEXT PRIMARY KEY, name TEXT NOT NULL, alt TEXT, grp INTEGER NOT NULL, kind TEXT NOT NULL,
                        category TEXT, lon REAL NOT NULL, lat REAL NOT NULL, rank REAL NOT NULL, population INTEGER,
                        named INTEGER NOT NULL, west REAL, south REAL, east REAL, north REAL) WITHOUT ROWID;
                    CREATE TABLE part (
                        folded TEXT NOT NULL, name TEXT NOT NULL, alt TEXT, grp INTEGER NOT NULL, kind TEXT NOT NULL,
                        rank REAL NOT NULL, west REAL NOT NULL, south REAL NOT NULL, east REAL NOT NULL, north REAL NOT NULL);
                    """)
            try db.execute(sql: "INSERT INTO meta (key, value) VALUES ('build', ?)", arguments: [key])
        }
        return queue
    }

    /// Where the scan is: the pass, the next tile ID and how far into the tile data it has read.
    private struct State {
        var pass = 0
        var cursor: UInt64 = 0
        var highWater: UInt64 = 0

        init(pass: Int) { self.pass = pass }

        init(_ db: GRDB.Database) throws {
            let rows = try Row.fetchAll(db, sql: "SELECT key, value FROM meta")
            let meta = rows.reduce(into: [String: String]()) { $0[$1[0]] = $1[1] }
            pass = meta["pass"].flatMap(Int.init) ?? 0
            cursor = meta["cursor"].flatMap(UInt64.init) ?? 0
            highWater = meta["high"].flatMap(UInt64.init) ?? 0
        }

        func save(_ db: GRDB.Database) throws {
            for (key, value) in [("pass", String(pass)), ("cursor", String(cursor)), ("high", String(highWater))] {
                try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", arguments: [key, value])
            }
        }
    }

    /// A pass's stretch of the tile data, for progress: clustered packs store tiles in ID order.
    private struct Span {
        var start: UInt64
        var end: UInt64
        var count: UInt64 { end > start ? end - start : 0 }
        func done(at offset: UInt64) -> UInt64 { min(count, offset > start ? offset - start : 0) }
    }

    private static func span(of pass: Pass, reader: PMTilesReader) -> Span {
        let next = PMTiles.firstTileID(z: pass.zoom + 1)
        let start = reader.entries(in: PMTiles.firstTileID(z: pass.zoom)..<next, limit: 1).first?.offset ?? 0
        let end = reader.entries(in: next..<UInt64.max, limit: 1).first?.offset ?? reader.header.dataLength
        return Span(start: start, end: max(start, end))
    }

    // MARK: Reading tiles

    /// Places and street pieces from some tiles, waiting to be saved.
    struct Found {
        var items: [Item] = []
        var parts: [Part] = []

        func save(_ db: GRDB.Database) throws {
            let insertItem = try db.cachedStatement(
                sql: """
                    INSERT OR IGNORE INTO item
                        (key, name, alt, grp, kind, category, lon, lat, rank, population, named, west, south, east, north)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """)
            for i in items {
                let b = i.bounds
                try insertItem.execute(arguments: [
                    i.key, i.name, i.alt, i.group.rawValue, i.kind, i.category, i.lon, i.lat, i.rank, i.population, i.named,
                    b?[0], b?[1], b?[2], b?[3],
                ])
            }
            let insertPart = try db.cachedStatement(
                sql: """
                    INSERT INTO part (folded, name, alt, grp, kind, rank, west, south, east, north)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """)
            for p in parts {
                try insertPart.execute(arguments: [p.folded, p.name, p.alt, p.group.rawValue, p.kind, p.rank, p.west, p.south, p.east, p.north])
            }
        }
    }

    /// A place at a point. `key` makes the same place seen twice (a label in two tiles, a
    /// point of interest mapped as two points) one row.
    struct Item: Equatable {
        var key: String
        var name: String
        var alt: String?
        var group: MapPlace.Group
        var kind: String
        var category: String?
        var lon: Double
        var lat: Double
        var rank: Double
        var population: Int?
        var named = true
        var bounds: [Double]?
    }

    /// A piece of a named line (a street or river) in one tile.
    struct Part: Equatable {
        var folded: String
        var name: String
        var alt: String?
        var group: MapPlace.Group
        var kind: String
        var rank: Double
        var west: Double
        var south: Double
        var east: Double
        var north: Double
        var center: (lon: Double, lat: Double) { ((west + east) / 2, (south + north) / 2) }
    }

    private static func read(_ data: Data, pass: Pass, z: Int, x: Int, y: Int, reader: PMTilesReader, into found: inout Found) {
        autoreleasepool {
            var layers = pass.layers
            if pass.childPOIs { layers.remove("pois") }
            let decoded = VectorTile.decode(data, layers: pass.childPOIs ? layers.union(["pois"]) : layers, properties: properties)
            extract(decoded.filter { layers.contains($0.name) }, z: z, x: x, y: y, into: &found)
            guard pass.childPOIs, decoded.contains(where: { $0.name == "pois" && !$0.features.isEmpty }) else { return }
            for cx in [2 * x, 2 * x + 1] {
                for cy in [2 * y, 2 * y + 1] {
                    guard let child = reader.tile(z: z + 1, x: cx, y: cy) else { continue }
                    extract(VectorTile.decode(child, layers: ["pois"], properties: properties), z: z + 1, x: cx, y: cy, into: &found)
                }
            }
        }
    }

    /// What a tile's layers add to the index.
    static func extract(_ layers: [VectorTile.Layer], z: Int, x: Int, y: Int, into found: inout Found) {
        for layer in layers {
            for f in layer.features {
                switch f.type {
                case .point:
                    if let item = item(f, layer: layer, z: z, x: x, y: y) { found.items.append(item) }
                case .line:
                    if let part = part(f, layer: layer, z: z, x: x, y: y) { found.parts.append(part) }
                default:
                    break
                }
            }
        }
    }

    /// The English name when there is one (the app is in English), and the local name beside it.
    static func names(_ f: VectorTile.Feature) -> (name: String, alt: String?) {
        let local = (f.properties["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let english = (f.properties["name:en"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = english.isEmpty ? local : english
        return (name, local.isEmpty || local == name ? nil : local)
    }

    static func item(_ f: VectorTile.Feature, layer: VectorTile.Layer, z: Int, x: Int, y: Int) -> Item? {
        guard let point = f.anchor else { return nil }
        // Labels whose anchor is in a tile's buffer belong to the neighbour.
        guard point.x >= 0, point.y >= 0, point.x < layer.extent, point.y < layer.extent else { return nil }
        let (name, alt) = names(f)
        let kind = f.properties["kind"]?.string ?? layer.name
        let group: MapPlace.Group
        let rank: Double
        var category: PlaceCategory?
        let population = f.properties["population"]?.number.map { Int($0) }
        switch layer.name {
        case "places":
            group = .place
            switch kind {
            case "country": rank = 1000
            case "region": rank = 900
            case "locality": rank = 100 + log10(Double(max(population ?? 0, 0)) + 1) * 50
            case "macrohood": rank = 140
            default: rank = 100
            }
        case "earth":
            guard kind == "island" else { return nil }
            group = .place
            rank = 120
        case "water":
            guard !["swimming_pool", "fountain", "dock"].contains(kind) else { return nil }
            group = .water
            rank = ["ocean", "sea"].contains(kind) ? 600 : (kind == "bay" || kind == "strait" ? 150 : 200)
        case "pois":
            category = PlaceCategory.of(kind: kind)
            guard category != nil || !PlaceKinds.ignoredPOIs.contains(kind) else { return nil }
            group = .poi
            rank = PlaceKinds.poiRank(kind: kind)
        default:
            return nil
        }
        guard !name.isEmpty || category != nil else { return nil }
        let ll = PMTiles.lonLat(z: z, x: Double(x) + point.x / layer.extent, y: Double(y) + point.y / layer.extent)
        // One of a name and kind per few hundred metres (points of interest) or a few kilometres;
        // unnamed points only at the same spot.
        let cell = name.isEmpty ? 0.000_01 : (group == .poi ? 0.002 : 0.02)
        let key = "\(name.searchFolded)|\(kind)|\(Int((ll.lat / cell).rounded()))|\(Int((ll.lon / cell).rounded()))"
        return Item(
            key: key, name: name.isEmpty ? MapPlace.label(kind: kind) : name, alt: alt, group: group, kind: kind,
            category: category?.id, lon: ll.lon, lat: ll.lat, rank: rank, population: layer.name == "places" ? population : nil,
            named: !name.isEmpty)
    }

    static func part(_ f: VectorTile.Feature, layer: VectorTile.Layer, z: Int, x: Int, y: Int) -> Part? {
        guard let b = f.bounds else { return nil }
        let (name, alt) = names(f)
        guard !name.isEmpty else { return nil }
        let kind = f.properties["kind"]?.string ?? ""
        let detail = f.properties["kind_detail"]?.string ?? ""
        let group: MapPlace.Group
        let style: (kind: String, rank: Double)?
        switch layer.name {
        case "roads":
            group = .street
            switch kind {
            case "highway": style = ("highway", 110)
            case "major_road": style = ("street", ["trunk", "primary"].contains(detail) ? 100 : (detail == "secondary" ? 95 : 90))
            case "minor_road": style = ("street", detail == "service" ? 50 : 75)
            case "other": style = ("street", 70)
            case "path":
                let indoors = ["corridor", "steps", "crossing", "platform", "elevator", "sidewalk"].contains(detail)
                style = indoors ? nil : ("path", 55)
            default: style = nil  // rail, ferry, aeroway
            }
        case "water":
            group = .water
            switch kind {
            case "river", "strait": style = (kind, 150)
            case "canal": style = (kind, 120)
            case "stream": style = (kind, 60)
            default: style = (kind.isEmpty ? "water" : kind, 40)
            }
        default:
            return nil
        }
        guard let style else { return nil }
        // Clipped to the tile: the buffer belongs to the neighbours.
        let e = layer.extent
        let nw = PMTiles.lonLat(z: z, x: Double(x) + min(max(b.minX, 0), e) / e, y: Double(y) + min(max(b.minY, 0), e) / e)
        let se = PMTiles.lonLat(z: z, x: Double(x) + min(max(b.maxX, 0), e) / e, y: Double(y) + min(max(b.maxY, 0), e) / e)
        return Part(
            folded: name.searchFolded, name: name, alt: alt, group: group, kind: style.kind, rank: style.rank, west: nw.lon, south: se.lat,
            east: se.lon, north: nw.lat)
    }

    // MARK: Finishing

    /// Pieces of one name whose boxes come within this many degrees (about 1.2 to 1.7 km) are one
    /// street: enough to bridge a stretch mapped under another name, not to join namesakes in
    /// neighbouring towns.
    static let mergeTolerance = 0.015

    /// One row per street or river: pieces of a name that touch or nearly touch, merged. Its
    /// point is the middle of the piece nearest the middle of the whole, so it's on the street.
    static func merge(_ parts: [Part], tolerance: Double = mergeTolerance) -> [Item] {
        guard !parts.isEmpty else { return [] }
        let sorted = parts.sorted { $0.west < $1.west }
        var parent = Array(sorted.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        for i in sorted.indices {
            var j = i + 1
            while j < sorted.count, sorted[j].west <= sorted[i].east + tolerance {
                if sorted[j].south <= sorted[i].north + tolerance, sorted[j].north >= sorted[i].south - tolerance {
                    parent[root(j)] = root(i)
                }
                j += 1
            }
        }
        var clusters: [Int: [Part]] = [:]
        var order: [Int] = []
        for i in sorted.indices {
            let r = root(i)
            if clusters[r] == nil { order.append(r) }
            clusters[r, default: []].append(sorted[i])
        }
        return order.compactMap { r -> Item? in
            guard let pieces = clusters[r], let top = pieces.max(by: { $0.rank < $1.rank }) else { return nil }
            let west = pieces.map(\.west).min() ?? top.west
            let south = pieces.map(\.south).min() ?? top.south
            let east = pieces.map(\.east).max() ?? top.east
            let north = pieces.map(\.north).max() ?? top.north
            let middle = ((west + east) / 2, (south + north) / 2)
            let best =
                pieces.min { a, b in
                    hypot(a.center.lon - middle.0, a.center.lat - middle.1) < hypot(b.center.lon - middle.0, b.center.lat - middle.1)
                } ?? top
            let key = "line|\(top.group.rawValue)|\(top.folded)|\(Int((best.center.lat * 1e5).rounded()))|\(Int((best.center.lon * 1e5).rounded()))"
            return Item(
                key: key, name: top.name, alt: top.alt, group: top.group, kind: top.kind, category: nil, lon: best.center.lon,
                lat: best.center.lat, rank: top.rank, population: nil, bounds: [west, south, east, north])
        }
    }

    /// Merges street pieces, then writes the index best first with each row's nearest town into
    /// a new file that replaces any old one in one step.
    private static func finish(_ queue: DatabaseQueue, pack: MapPack, folder: URL) throws {
        let final = PlaceIndex.file(packID: pack.id, in: folder)
        let temp = folder.appendingPathComponent("\(pack.id).sqlite.tmp")
        try? FileManager.default.removeItem(at: temp)
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "ATTACH DATABASE ? AS out", arguments: [temp.path])
            try db.inTransaction {
                try mergeParts(db)
                let towns = try Row.fetchAll(db, sql: "SELECT name, lon, lat FROM item WHERE grp = 0 AND kind = 'locality'")
                let nearest = NearestTown(towns.map { row -> (name: String, lon: Double, lat: Double) in (row[0], row[1], row[2]) })
                var writer = try PlaceIndex.Writer(db, schema: "out")
                let rows = try Row.fetchCursor(
                    db,
                    sql: """
                        SELECT name, alt, grp, kind, category, lon, lat, rank, population, named, west, south, east, north
                        FROM item ORDER BY rank DESC, name
                        """)
                while let row = try rows.next() {
                    let group = MapPlace.Group(rawValue: row[2]) ?? .place
                    let kind: String = row[3]
                    let lon: Double = row[5]
                    let lat: Double = row[6]
                    let west: Double? = row[10]
                    let south: Double? = row[11]
                    let east: Double? = row[12]
                    let north: Double? = row[13]
                    var bounds: [Double]?
                    if let west, let south, let east, let north { bounds = [west, south, east, north] }
                    let ownsName = group == .place && ["country", "region", "locality"].contains(kind)
                    try writer.insert(
                        PlaceRecord(
                            name: row[0], alt: row[1], group: group, kind: kind, category: row[4], lon: lon, lat: lat, rank: row[7],
                            population: row[8], near: ownsName ? nil : nearest.name(lon: lon, lat: lat), bounds: bounds, named: row[9]))
                }
                try writer.finish(packID: pack.id, bytes: pack.bytes)
                return .commit
            }
        }
        try queue.close()
        // rename(2) replaces an old index in one step.
        guard rename(temp.path, final.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        for name in PlaceIndex.buildFiles(pack.id) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Street pieces, one name at a time, merged into `item`.
    private static func mergeParts(_ db: GRDB.Database) throws {
        let insert = try db.cachedStatement(
            sql: """
                INSERT OR IGNORE INTO item
                    (key, name, alt, grp, kind, category, lon, lat, rank, population, named, west, south, east, north)
                VALUES (?, ?, ?, ?, ?, NULL, ?, ?, ?, NULL, 1, ?, ?, ?, ?)
                """)
        func flush(_ parts: [Part]) throws {
            for i in merge(parts) {
                let b = i.bounds ?? [i.lon, i.lat, i.lon, i.lat]
                try insert.execute(arguments: [i.key, i.name, i.alt, i.group.rawValue, i.kind, i.lon, i.lat, i.rank, b[0], b[1], b[2], b[3]])
            }
        }
        let rows = try Row.fetchCursor(
            db, sql: "SELECT folded, name, alt, grp, kind, rank, west, south, east, north FROM part ORDER BY grp, folded")
        var pending: [Part] = []
        while let row = try rows.next() {
            let part = Part(
                folded: row[0], name: row[1], alt: row[2], group: MapPlace.Group(rawValue: row[3]) ?? .street, kind: row[4],
                rank: row[5], west: row[6], south: row[7], east: row[8], north: row[9])
            if let first = pending.first, first.folded != part.folded || first.group != part.group {
                try flush(pending)
                pending.removeAll(keepingCapacity: true)
            }
            pending.append(part)
        }
        try flush(pending)
        try db.execute(sql: "DELETE FROM part")
    }
}

/// The nearest town or city to a point, from the pack's own places: what a row's subtitle names
/// ("Street · Toronto"). Looks about 25 to 50 km around.
struct NearestTown {
    private static let cell = 0.25
    private var grid: [Int64: [(name: String, lon: Double, lat: Double)]] = [:]

    init(_ towns: [(name: String, lon: Double, lat: Double)]) {
        for town in towns { grid[Self.key(Self.cellOf(town.lon), Self.cellOf(town.lat)), default: []].append(town) }
    }

    func name(lon: Double, lat: Double) -> String? {
        let cx = Self.cellOf(lon)
        let cy = Self.cellOf(lat)
        var best: (name: String, d: Double)?
        for dx: Int64 in -1...1 {
            for dy: Int64 in -1...1 {
                for town in grid[Self.key(cx + dx, cy + dy)] ?? [] {
                    let d = PlaceDistance.meters(from: (lon, lat), to: (town.lon, town.lat))
                    if best.map({ d < $0.d }) ?? true { best = (town.name, d) }
                }
            }
        }
        return best?.name
    }

    private static func cellOf(_ v: Double) -> Int64 { Int64((v / cell).rounded(.down)) }
    private static func key(_ x: Int64, _ y: Int64) -> Int64 { x &* 4096 &+ y }
}
