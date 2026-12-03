import Foundation
import GRDB

extension AppPaths {
    /// Place indexes, one SQLite file per installed map pack, readable only by this user.
    static var placeIndexes: URL {
        let url = cache.appendingPathComponent("places", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        restrictToOwner(url)
        return url.resolvingSymlinksInPath()
    }
}

/// One place to store in an index.
struct PlaceRecord: Sendable {
    var name: String
    var alt: String?
    var group: MapPlace.Group
    var kind: String
    var category: String?
    var lon: Double
    var lat: Double
    var rank: Double
    var population: Int?
    var near: String?
    /// West, south, east, north, for streets and rivers.
    var bounds: [Double]?
    var named = true
}

/// One map pack's places, streets and points of interest in SQLite: `<pack id>.sqlite` in
/// `AppPaths.placeIndexes`, written once by `PlaceIndexBuilder` and only read after. Rows are
/// numbered best first (by rank), so a full-text match read in rowid order meets the most
/// important places first and can stop early. `place_fts` (FTS5, contentless, every word
/// indexed for 1 to 3 letter prefixes) holds the names; `place_category` finds a category's
/// places in a band of latitude.
///
/// The file is current while its `meta` says this `schemaVersion`, the pack's id and its size
/// in bytes; anything else is deleted and built again. Bump `schemaVersion` whenever what a
/// build writes changes (tables, ranks, categories, the zooms it reads).
final class PlaceIndex: Sendable {
    static let schemaVersion = 1

    let packID: String
    let packBytes: Int64
    /// Rows with a name.
    let count: Int
    private let queue: DatabaseQueue

    private init(packID: String, packBytes: Int64, count: Int, queue: DatabaseQueue) {
        self.packID = packID
        self.packBytes = packBytes
        self.count = count
        self.queue = queue
    }

    // MARK: Files

    /// Pack ids name files here, so only plain ones are indexed.
    static func isSafe(packID: String) -> Bool {
        !packID.isEmpty && packID.count <= 120 && !packID.hasPrefix(".")
            && packID.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
    }

    static func file(packID: String, in folder: URL) -> URL { folder.appendingPathComponent("\(packID).sqlite") }

    /// Deletes a pack's index and anything a build left behind.
    static func remove(packID: String, in folder: URL) {
        guard isSafe(packID: packID) else { return }
        for name in ["\(packID).sqlite", "\(packID).sqlite.tmp", "\(packID).sqlite.tmp-journal"] + buildFiles(packID) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    static func buildFiles(_ packID: String) -> [String] {
        ["\(packID).building.sqlite", "\(packID).building.sqlite-wal", "\(packID).building.sqlite-shm"]
    }

    /// Pack ids with an index or an unfinished build in the folder.
    static func indexedPackIDs(in folder: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var out = Set<String>()
        for name in names {
            for suffix in [".building.sqlite", ".sqlite"] where name.hasSuffix(suffix) {
                out.insert(String(name.dropLast(suffix.count)))
                break
            }
        }
        return out
    }

    /// The pack's index if it's on disk and current; a stale or damaged one is deleted.
    static func open(packID: String, bytes: Int64, in folder: URL) -> PlaceIndex? {
        guard isSafe(packID: packID) else { return nil }
        let url = file(packID: packID, in: folder)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var config = Configuration()
        config.readonly = true
        config.label = "places-\(packID)"
        do {
            let queue = try DatabaseQueue(path: url.path, configuration: config)
            let meta = try queue.read { db in
                try Row.fetchAll(db, sql: "SELECT key, value FROM meta").reduce(into: [String: String]()) { $0[$1[0]] = $1[1] }
            }
            guard meta["schema"] == String(schemaVersion), meta["pack"] == packID, meta["bytes"] == String(bytes),
                let count = meta["count"].flatMap(Int.init)
            else {
                try? queue.close()
                remove(packID: packID, in: folder)
                return nil
            }
            return PlaceIndex(packID: packID, packBytes: bytes, count: count, queue: queue)
        } catch {
            remove(packID: packID, in: folder)
            return nil
        }
    }

    /// Writes an index straight from records, best first: for tests and benchmarks. Builds go
    /// through `PlaceIndexBuilder`, which writes with the same `Writer`.
    static func write(_ records: [PlaceRecord], packID: String, bytes: Int64, in folder: URL) throws {
        let url = file(packID: packID, in: folder)
        try? FileManager.default.removeItem(at: url)
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in
            var writer = try Writer(db, schema: "main")
            for record in records.sorted(by: { $0.rank > $1.rank }) { try writer.insert(record) }
            try writer.finish(packID: packID, bytes: bytes)
        }
        try queue.close()
    }

    // MARK: Writing

    /// Creates the index's tables in `schema` (a database attached to the build's) and fills
    /// them; rows must come best first.
    struct Writer {
        private let db: GRDB.Database
        private let schema: String
        private let insertPlace: Statement
        private let insertText: Statement
        private var nextID: Int64 = 1
        private var named = 0

        init(_ db: GRDB.Database, schema: String) throws {
            self.db = db
            self.schema = schema
            try db.execute(
                sql: """
                    CREATE TABLE \(schema).meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    CREATE TABLE \(schema).place (
                        id INTEGER PRIMARY KEY, name TEXT NOT NULL, folded TEXT NOT NULL, alt TEXT, grp INTEGER NOT NULL,
                        kind TEXT NOT NULL, category TEXT, lon REAL NOT NULL, lat REAL NOT NULL, rank REAL NOT NULL,
                        population INTEGER, near TEXT, west REAL, south REAL, east REAL, north REAL, named INTEGER NOT NULL);
                    CREATE VIRTUAL TABLE \(schema).place_fts USING fts5(
                        names, content='', tokenize='unicode61 remove_diacritics 2', prefix='1 2 3');
                    """)
            insertPlace = try db.makeStatement(
                sql: """
                    INSERT INTO \(schema).place
                        (id, name, folded, alt, grp, kind, category, lon, lat, rank, population, near, west, south, east, north, named)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """)
            insertText = try db.makeStatement(sql: "INSERT INTO \(schema).place_fts (rowid, names) VALUES (?, ?)")
        }

        mutating func insert(_ r: PlaceRecord) throws {
            let id = nextID
            nextID += 1
            let b = r.bounds?.count == 4 ? r.bounds : nil
            try insertPlace.execute(arguments: [
                id, r.name, r.name.searchFolded, r.alt, r.group.rawValue, r.kind, r.category, r.lon, r.lat, r.rank,
                r.population, r.near, b?[0], b?[1], b?[2], b?[3], r.named,
            ])
            guard r.named else { return }
            named += 1
            try insertText.execute(arguments: [id, PlaceSearch.indexText(name: r.name, alt: r.alt)])
        }

        func finish(packID: String, bytes: Int64) throws {
            try db.execute(sql: "INSERT INTO \(schema).place_fts (place_fts) VALUES ('optimize')")
            try db.execute(sql: "CREATE INDEX \(schema).place_category ON place (category, lat) WHERE category IS NOT NULL")
            let meta: [(String, String)] = [
                ("schema", String(PlaceIndex.schemaVersion)), ("pack", packID), ("bytes", String(bytes)), ("count", String(named)),
            ]
            for (key, value) in meta {
                try db.execute(sql: "INSERT INTO \(schema).meta (key, value) VALUES (?, ?)", arguments: [key, value])
            }
        }
    }

    // MARK: Queries

    private static let columns =
        "p.id, p.name, p.folded, p.alt, p.grp, p.kind, p.category, p.lon, p.lat, p.rank, p.population, p.near, p.west, p.south, p.east, p.north, p.named"

    /// Places whose words start with the typed words: the most important few hundred, plus
    /// those within about 25 km of `near` (the map's centre), so a small street nearby isn't
    /// lost behind bigger places far away.
    func candidates(matching query: String, near: (lon: Double, lat: Double)?) -> [PlaceSearch.Candidate] {
        guard let match = PlaceSearch.matchExpression(query) else { return [] }
        return
            (try? queue.read { db -> [PlaceSearch.Candidate] in
                var rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.columns) FROM place p
                        WHERE p.id IN (SELECT rowid FROM place_fts WHERE place_fts MATCH ? ORDER BY rowid LIMIT 300)
                        """,
                    arguments: [match])
                if let near {
                    let box = Self.box(around: near, km: 25)
                    rows += try Row.fetchAll(
                        db,
                        sql: """
                            SELECT \(Self.columns)
                            FROM (SELECT rowid AS r FROM place_fts WHERE place_fts MATCH ? LIMIT 5000) f JOIN place p ON p.id = f.r
                            WHERE p.lon BETWEEN ? AND ? AND p.lat BETWEEN ? AND ? LIMIT 200
                            """,
                        arguments: [match, box[0], box[2], box[1], box[3]])
                }
                var seen = Set<Int64>()
                return rows.compactMap { row in seen.insert(row[0]).inserted ? Self.candidate(row) : nil }
            }) ?? []
    }

    /// A category's places in a box (west, south, east, north), at most `limit`.
    func places(category: String, in box: [Double], limit: Int) -> [PlaceSearch.Candidate] {
        (try? queue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(Self.columns) FROM place p
                    WHERE p.category = ? AND p.lat BETWEEN ? AND ? AND p.lon BETWEEN ? AND ? LIMIT ?
                    """,
                arguments: [category, box[1], box[3], box[0], box[2], limit]
            ).map(Self.candidate)
        }) ?? []
    }

    /// West, south, east, north around a point.
    static func box(around p: (lon: Double, lat: Double), km: Double) -> [Double] {
        let dLat = km / 111.2
        let dLon = km / (111.2 * max(0.01, cos(p.lat * .pi / 180)))
        return [p.lon - dLon, p.lat - dLat, p.lon + dLon, p.lat + dLat]
    }

    private static func candidate(_ row: Row) -> PlaceSearch.Candidate {
        let name: String = row[1]
        let folded: String = row[2]
        let alt: String? = row[3]
        let group = MapPlace.Group(rawValue: row[4]) ?? .place
        let west: Double? = row[12]
        let south: Double? = row[13]
        let east: Double? = row[14]
        let north: Double? = row[15]
        var bounds: [Double]?
        if let west, let south, let east, let north { bounds = [west, south, east, north] }
        let place = MapPlace(
            name: name, kind: row[5], lon: row[7], lat: row[8], rank: row[9], population: row[10], group: group,
            category: row[6], near: row[11], bounds: bounds)
        return PlaceSearch.Candidate(
            place: place, folded: PlaceSearch.normalized(folded), alt: alt.map(PlaceSearch.normalized), named: row[16])
    }
}
