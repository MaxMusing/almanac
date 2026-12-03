import XCTest

@testable import Almanac

/// The place index: tile walking, what features become, street merging, ranking, categories and
/// distances on synthetic data, then the whole path on real Protomaps extracts in `fixtures/maps`.
final class PlaceIndexTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-places-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Tiles

    func testTileIDsRoundTrip() {
        XCTAssertEqual(PMTiles.firstTileID(z: 0), 0)
        XCTAssertEqual(PMTiles.firstTileID(z: 1), 1)
        XCTAssertEqual(PMTiles.firstTileID(z: 2), 5)
        XCTAssertEqual(PMTiles.firstTileID(z: 3), 21)
        for (z, x, y) in [(0, 0, 0), (1, 1, 0), (2, 3, 1), (12, 3423, 1763), (14, 4578, 5979), (15, 9157, 11_958)] {
            let t = PMTiles.tile(id: PMTiles.tileID(z: z, x: x, y: y))
            XCTAssertEqual([t.z, t.x, t.y], [z, x, y])
        }
        XCTAssertEqual(PMTiles.tile(id: 19_078_479).z, 12)
    }

    func testEntriesWalkLeavesWithinARange() throws {
        // Enough entries that the directory splits into leaves.
        let entries = (0..<20_000).map {
            PMTiles.Entry(tileID: UInt64(100 + $0 * 2), offset: 0, length: 1, runLength: $0 == 10 ? 2 : 1)
        }
        let url = folder.appendingPathComponent("leaves.pmtiles")
        try TestPack.write(entries: entries, data: Data([0]), maxZoom: 12, to: url)
        let reader = try PMTilesReader(url: url)

        let some = reader.entries(in: 5_000..<5_100, limit: 1000)
        XCTAssertEqual(some.first?.tileID, 5_000)
        XCTAssertEqual(some.count, 50)
        XCTAssertTrue(zip(some, some.dropFirst()).allSatisfy { $0.tileID < $1.tileID })
        XCTAssertEqual(reader.entries(in: 0..<UInt64.max, limit: 7).count, 7)
        XCTAssertTrue(reader.entries(in: 0..<100, limit: 10).isEmpty)
        // A run that starts before the range but reaches into it (tile 120, two long).
        XCTAssertEqual(reader.entries(in: 121..<122, limit: 10).map(\.tileID), [120])
        XCTAssertEqual(reader.entries(in: 39_000..<UInt64.max, limit: 1000).count, 550)
    }

    // MARK: Reading features

    func testExtractKeepsLabelsStreetsAndUsefulPOIs() {
        let tile = TestTile.tile([
            TestTile.layer(
                "places",
                [
                    .point(["name": .string("Toronto"), "kind": .string("locality"), "population": .int(2_700_000)], 100, 100),
                    // Anchored in the buffer: the neighbour's label.
                    .point(["name": .string("Mississauga"), "kind": .string("locality")], 4200, 100),
                ]),
            TestTile.layer(
                "roads",
                [
                    .line(["name": .string("King Street"), "kind": .string("minor_road")], [(0, 2000), (4096, 2010)]),
                    .line(["name": .string("Kingston Subdivision"), "kind": .string("rail")], [(0, 1000), (4096, 1000)]),
                    .line(["kind": .string("major_road")], [(0, 3000), (4096, 3000)]),
                ]),
            TestTile.layer(
                "pois",
                [
                    .point(["name": .string("College Street"), "kind": .string("bus_stop")], 500, 500),
                    .point(["kind": .string("bench")], 600, 600),
                    .point(["kind": .string("drinking_water")], 700, 700),
                    .point(["name": .string("Toronto General Hospital"), "kind": .string("hospital")], 800, 800),
                    .point(["name": .string("Montréal Bagels"), "name:en": .string("Montreal Bagels"), "kind": .string("bakery")], 900, 900),
                ]),
        ])
        var found = PlaceIndexBuilder.Found()
        PlaceIndexBuilder.extract(VectorTile.decode(tile, properties: PlaceIndexBuilder.properties), z: 0, x: 0, y: 0, into: &found)

        XCTAssertEqual(found.items.map(\.name).sorted(), ["Drinking water", "Montreal Bagels", "Toronto", "Toronto General Hospital"])
        let toronto = found.items.first { $0.name == "Toronto" }
        XCTAssertEqual(toronto?.population, 2_700_000)
        XCTAssertEqual(toronto?.group, .place)
        let water = found.items.first { $0.kind == "drinking_water" }
        XCTAssertEqual(water?.category, "water")
        XCTAssertEqual(water?.named, false)
        let hospital = found.items.first { $0.kind == "hospital" }
        XCTAssertEqual(hospital?.category, "hospital")
        XCTAssertEqual(hospital?.rank, 90)
        XCTAssertEqual(found.items.first { $0.kind == "bakery" }?.alt, "Montréal Bagels")

        XCTAssertEqual(found.parts.map(\.name), ["King Street"])
        let king = found.parts[0]
        XCTAssertEqual(king.group, .street)
        XCTAssertEqual(king.kind, "street")
        XCTAssertEqual(king.west, -180, accuracy: 0.001)
        XCTAssertEqual(king.east, 180, accuracy: 0.001)
    }

    func testMergeJoinsPiecesOfAStreetAcrossTiles() {
        func piece(_ name: String, _ west: Double, _ east: Double, lat: Double = 43.65, rank: Double = 75) -> PlaceIndexBuilder.Part {
            PlaceIndexBuilder.Part(
                folded: name.searchFolded, name: name, alt: nil, group: .street, kind: "street", rank: rank, west: west,
                south: lat - 0.001, east: east, north: lat + 0.001)
        }
        // Three pieces in neighbouring tiles (touching, one with a small gap) and a namesake far away.
        let items = PlaceIndexBuilder.merge([
            piece("College Street", -79.410, -79.387),
            piece("College Street", -79.387, -79.365, rank: 90),
            piece("College Street", -79.360, -79.340),
            piece("College Street", -80.500, -80.480, lat: 44.5),
        ])
        XCTAssertEqual(items.count, 2)
        let merged = items.first { $0.bounds?[0] == -79.410 }
        XCTAssertEqual(merged?.bounds?[2], -79.340)
        XCTAssertEqual(merged?.rank, 90)
        // On the street, near the middle of it.
        XCTAssertEqual(merged?.lat ?? 0, 43.65, accuracy: 0.001)
        XCTAssertEqual(merged?.lon ?? 0, -79.376, accuracy: 0.01)
        XCTAssertEqual(merged?.group, .street)
    }

    func testPlanFollowsWhatEachZoomHolds() {
        func pack(_ bounds: [Double], maxZoom: Int, overview: Bool = false) -> MapPack {
            MapPack(
                id: "p", name: "P", file: URL(fileURLWithPath: "/dev/null"), bytes: 1, bounds: bounds, minZoom: 0,
                maxZoom: maxZoom, isOverview: overview)
        }
        let world = PlaceIndexBuilder.plan(for: pack([-180, -85.0511, 180, 85.0511], maxZoom: 8, overview: true))
        XCTAssertEqual(world, [PlaceIndexBuilder.Pass(zoom: 6, layers: ["places", "water", "earth"])])

        let ontario = PlaceIndexBuilder.plan(for: pack([-84.8, 41.66, -74.32, 46.6], maxZoom: 14))
        XCTAssertEqual(ontario.map(\.zoom), [12, 14])
        XCTAssertEqual(ontario[1].layers, ["roads", "water", "pois", "earth"])
        XCTAssertFalse(ontario[1].childPOIs)

        let toronto = PlaceIndexBuilder.plan(for: pack([-80, 43.3, -78.8, 44.1], maxZoom: 15))
        XCTAssertEqual(toronto.map(\.zoom), [12, 14])
        XCTAssertTrue(toronto[1].childPOIs)

        let africa = PlaceIndexBuilder.plan(for: pack([-26, -35, 52, 38], maxZoom: 10))
        XCTAssertEqual(africa, [PlaceIndexBuilder.Pass(zoom: 10, layers: ["places", "earth", "water", "roads", "pois"])])
    }

    func testNearestTown() {
        let towns = NearestTown([("Toronto", -79.38, 43.65), ("Mississauga", -79.64, 43.59), ("Ottawa", -75.70, 45.42)])
        XCTAssertEqual(towns.name(lon: -79.39, lat: 43.66), "Toronto")
        XCTAssertEqual(towns.name(lon: -79.60, lat: 43.60), "Mississauga")
        XCTAssertNil(towns.name(lon: -77.5, lat: 44.5))
    }

    // MARK: Search logic

    func testNormalizingAndTheFullTextQuery() {
        XCTAssertEqual(PlaceSearch.normalized("  St. Michael’s   HOSPITAL "), "st michaels hospital")
        XCTAssertEqual(PlaceSearch.normalized("Montréal-Nord"), "montreal nord")
        XCTAssertEqual(PlaceSearch.matchExpression("queen st"), "\"queen\"* \"st\"*")
        XCTAssertEqual(PlaceSearch.matchExpression("\"; DROP TABLE place --"), "\"drop\"* \"table\"* \"place\"*")
        XCTAssertNil(PlaceSearch.matchExpression(" -- "))
        XCTAssertEqual(PlaceSearch.indexText(name: "St. Michael's", alt: nil), "st. michael's st michaels")
        XCTAssertEqual(PlaceSearch.indexText(name: "Montreal", alt: "Montréal"), "montreal montreal")
    }

    func testRankingPrefersWholeNamesImportanceAndNearness() {
        func candidate(_ name: String, kind: String, group: MapPlace.Group, rank: Double, lon: Double, lat: Double) -> PlaceSearch.Candidate {
            let place = MapPlace(name: name, kind: kind, lon: lon, lat: lat, rank: rank, population: nil, group: group)
            return PlaceSearch.Candidate(place: place, folded: PlaceSearch.normalized(name), alt: nil)
        }
        let cityHall = (lon: -79.3832, lat: 43.6532)
        let near = candidate("Main Street", kind: "street", group: .street, rank: 75, lon: -79.30, lat: 43.68)
        let far = candidate("Main Street", kind: "street", group: .street, rank: 75, lon: -75.70, lat: 45.42)
        let ranked = PlaceSearch.ranked([far, near], query: "main st", near: cityHall, limit: 5)
        XCTAssertEqual(ranked.map(\.lon), [-79.30, -75.70])

        // A long street's point can be far off; what counts is how near any of it is.
        var yonge = candidate("Yonge Street", kind: "street", group: .street, rank: 90, lon: -79.41, lat: 43.75)
        yonge.place.bounds = [-79.43, 43.64, -79.37, 43.85]
        let terminal = candidate("Yonge", kind: "ferry_terminal", group: .poi, rank: 40, lon: -79.37, lat: 43.64)
        XCTAssertEqual(PlaceSearch.ranked([terminal, yonge], query: "yonge", near: cityHall, limit: 5).first?.name, "Yonge Street")

        let city = candidate("Toronto", kind: "locality", group: .place, rank: 422, lon: -79.38, lat: 43.65)
        let hospital = candidate("Toronto General Hospital", kind: "hospital", group: .poi, rank: 90, lon: -79.39, lat: 43.66)
        XCTAssertEqual(PlaceSearch.ranked([hospital, city], query: "toronto", near: nil, limit: 5).map(\.name), ["Toronto", "Toronto General Hospital"])
    }

    func testRepeatsAcrossPacksAreDropped() {
        func candidate(_ name: String, group: MapPlace.Group, lon: Double, named: Bool = true) -> PlaceSearch.Candidate {
            let place = MapPlace(name: name, kind: "k", lon: lon, lat: 43.65, rank: 50, population: nil, group: group)
            return PlaceSearch.Candidate(place: place, folded: PlaceSearch.normalized(name), alt: nil, named: named)
        }
        let kept = PlaceSearch.distinct(
            [
                candidate("Toronto", group: .place, lon: -79.38),
                candidate("Toronto", group: .place, lon: -79.40),  // the world map's Toronto
                candidate("Mount Sinai Hospital", group: .poi, lon: -79.3918),
                candidate("Mount Sinai Hospital", group: .poi, lon: -79.3903),  // 120 m away
                candidate("Mount Sinai Hospital", group: .poi, lon: -79.30),
                candidate("Drinking water", group: .poi, lon: -79.3800, named: false),
                candidate("Drinking water", group: .poi, lon: -79.3790, named: false),  // 80 m away: another tap
            ], limit: 10)
        XCTAssertEqual(kept.map(\.lon), [-79.38, -79.3918, -79.30, -79.3800, -79.3790])
        XCTAssertEqual(PlaceSearch.distinct(Array(repeating: candidate("A", group: .poi, lon: 0, named: false), count: 1), limit: 0).count, 0)

        // Two stretches of one road, their points 8 km apart but their ends 1 km apart.
        var north = candidate("Parry Sound Drive", group: .street, lon: -80.00)
        north.place.bounds = [-80.05, 43.60, -79.96, 43.70]
        var south = candidate("Parry Sound Drive", group: .street, lon: -79.90)
        south.place.bounds = [-79.95, 43.50, -79.85, 43.60]
        XCTAssertEqual(PlaceSearch.distinct([north, south], limit: 10).count, 1)
    }

    func testGroupingKeepsTheBestGroupFirst() {
        func place(_ name: String, _ group: MapPlace.Group) -> MapPlace {
            MapPlace(name: name, kind: "k", lon: 0, lat: 0, rank: 0, population: nil, group: group)
        }
        let groups = PlaceSearch.grouped([place("a", .street), place("b", .poi), place("c", .street), place("d", .place)])
        XCTAssertEqual(groups.map(\.group), [.street, .poi, .place])
        XCTAssertEqual(groups[0].places.map(\.name), ["a", "c"])
    }

    func testCategoriesComeFromTypedWords() {
        XCTAssertEqual(PlaceCategory.matching("pharm").map(\.id), ["pharmacy"])
        XCTAssertEqual(PlaceCategory.matching("gas").map(\.id), ["fuel"])
        XCTAssertEqual(PlaceCategory.matching("Where's the nearest hospital?").map(\.id), ["hospital"])
        XCTAssertEqual(PlaceCategory.matching("drinking water").map(\.id), ["water"])
        XCTAssertTrue(PlaceCategory.matching("ph").isEmpty)
        XCTAssertTrue(PlaceCategory.matching("mar").isEmpty, "three letters aren't enough to guess a category")
        XCTAssertTrue(PlaceCategory.matching("Queen Street").isEmpty)
        XCTAssertEqual(PlaceCategory.of(kind: "drinking_water")?.id, "water")
        XCTAssertEqual(PlaceCategory.of(kind: "emergency_room")?.id, "hospital")
        XCTAssertNil(PlaceCategory.of(kind: "bench"))
        XCTAssertEqual(Set(PlaceCategory.all.map(\.id)).count, PlaceCategory.all.count)
        let kinds = PlaceCategory.all.flatMap(\.kinds)
        XCTAssertEqual(Set(kinds).count, kinds.count, "a kind belongs to one category")
        XCTAssertTrue(PlaceKinds.ignoredPOIs.isDisjoint(with: kinds))
    }

    func testDistancesAndHowTheyRead() {
        let toronto = (lon: -79.3832, lat: 43.6532)
        let montreal = (lon: -73.5673, lat: 45.5017)
        XCTAssertEqual(PlaceDistance.meters(from: toronto, to: montreal) / 1000, 504, accuracy: 3)
        XCTAssertEqual(PlaceDistance.meters(from: toronto, to: toronto), 0)

        let ca = Locale(identifier: "en_CA")
        XCTAssertEqual(Format.distance(42, locale: ca), "40 m")
        XCTAssertEqual(Format.distance(812, locale: ca), "800 m")
        XCTAssertEqual(Format.distance(980, locale: ca), "1.0 km")
        XCTAssertEqual(Format.distance(1234, locale: ca), "1.2 km")
        XCTAssertEqual(Format.distance(12_345, locale: ca), "12 km")
        XCTAssertEqual(Format.distance(1234, locale: Locale(identifier: "fr_FR")), "1,2 km")
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(Format.distance(100, locale: us), "350 ft")
        XCTAssertEqual(Format.distance(804.672, locale: us), "0.5 mi")
        XCTAssertEqual(Format.distance(32_186.88, locale: us), "20 mi")
    }

    func testPlaceSubtitleAndZoom() {
        var street = MapPlace(name: "College Street", kind: "street", lon: -79.4, lat: 43.66, rank: 75, population: nil, group: .street)
        XCTAssertEqual(street.subtitle, "Street")
        street.near = "Toronto"
        XCTAssertEqual(street.subtitle, "Street · Toronto")
        street.bounds = [-79.43, 43.65, -79.38, 43.67]
        XCTAssertEqual(street.zoom, 11.8, accuracy: 0.2)
        let city = MapPlace(name: "Toronto", kind: "locality", lon: -79.38, lat: 43.65, rank: 0, population: 2_700_000, near: "Toronto")
        XCTAssertEqual(city.subtitle, "City")
        XCTAssertEqual(MapPlace.label(kind: "drinking_water"), "Drinking water")
        XCTAssertNotEqual(
            MapPlace(name: "Drinking water", kind: "drinking_water", lon: -79.38, lat: 43.65, rank: 0, population: nil).id,
            MapPlace(name: "Drinking water", kind: "drinking_water", lon: -79.3801, lat: 43.65, rank: 0, population: nil).id)
    }

    // MARK: Building from a synthetic pack

    func testBuildFromASyntheticPack() throws {
        let tile = TestTile.tile([
            TestTile.layer(
                "places",
                [
                    .point(["name": .string("Toronto"), "kind": .string("locality"), "population": .int(2_700_000)], 1024, 1500),
                    .point(["name": .string("Montréal"), "kind": .string("locality"), "population": .int(1_700_000)], 1200, 1450),
                ]),
            TestTile.layer("roads", [.point(["name": .string("Queen Street")], 10, 10)]),
        ])
        let url = folder.appendingPathComponent("one.pmtiles")
        try TestPack.write(entries: [PMTiles.Entry(tileID: 0, offset: 0, length: UInt32(tile.count), runLength: 1)], data: tile, maxZoom: 0, to: url)
        let reader = try PMTilesReader(url: url)
        let pack = MapPack(
            id: "one", name: "One", file: url, bytes: Int64(reader.fileSize), bounds: [-180, -85, 180, 85], minZoom: 0, maxZoom: 0,
            isOverview: true)
        let index = try XCTUnwrap(PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: folder))
        XCTAssertEqual(index.count, 2)
        XCTAssertEqual(Gazetteer.search("toron", near: nil, limit: 5, in: [index]).first?.name, "Toronto")
        XCTAssertEqual(Gazetteer.search("toron", near: nil, limit: 5, in: [index]).first?.kindLabel, "City")
        XCTAssertEqual(Gazetteer.search("montreal", near: nil, limit: 5, in: [index]).first?.name, "Montréal")
        XCTAssertEqual(Gazetteer.search("MONTRÉAL", near: nil, limit: 5, in: [index]).first?.name, "Montréal")
        XCTAssertTrue(Gazetteer.search("queen", near: nil, limit: 5, in: [index]).isEmpty)
        // Only the index is left behind.
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("one.") }
        XCTAssertEqual(files.sorted(), ["one.pmtiles", "one.sqlite"])
    }

    // MARK: Real data (fixtures/maps)

    func testTorontoFixtureFindsHospitalsStreetsAndCategories() throws {
        let (pack, reader) = try fixture("toronto-downtown")
        let start = Date()
        let index = try XCTUnwrap(PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: folder))
        print("MAP-INDEX-TIMING fixture toronto-downtown build: \(Int(Date().timeIntervalSince(start) * 1000)) ms, \(index.count) places")
        XCTAssertGreaterThan(index.count, 1000)

        let cityHall = (lon: -79.3832, lat: 43.6532)
        let tgh = try XCTUnwrap(Gazetteer.search("toronto general", near: cityHall, limit: 5, in: [index]).first)
        XCTAssertEqual(tgh.name, "Toronto General Hospital")
        XCTAssertEqual(tgh.group, .poi)
        XCTAssertEqual(tgh.category, "hospital")
        XCTAssertEqual(tgh.subtitle, "Hospital · Toronto")
        XCTAssertEqual(tgh.lat, 43.6586, accuracy: 0.001)
        XCTAssertEqual(tgh.lon, -79.3882, accuracy: 0.001)

        // College Street crosses z14 tiles (the line between x 4578 and 4579 is at -79.3872): one street.
        let college = Gazetteer.search("college street", near: cityHall, limit: 10, in: [index]).filter { $0.name == "College Street" }
        XCTAssertEqual(college.count, 1)
        let street = try XCTUnwrap(college.first)
        XCTAssertEqual(street.group, .street)
        let bounds = try XCTUnwrap(street.bounds)
        XCTAssertLessThan(bounds[0], -79.3873)
        XCTAssertGreaterThan(bounds[2], -79.3871)

        XCTAssertEqual(Gazetteer.search("cafe plenty", near: nil, limit: 3, in: [index]).first?.name, "Café Plenty")
        XCTAssertEqual(Gazetteer.search("CAFÉ PLEN", near: nil, limit: 3, in: [index]).first?.name, "Café Plenty")
        XCTAssertEqual(Gazetteer.search("st michaels hosp", near: nil, limit: 3, in: [index]).first?.name, "St. Michael's Hospital")

        let atTGH = (lon: tgh.lon, lat: tgh.lat)
        let hospitals = Gazetteer.nearest(category: "hospital", to: atTGH, limit: 5, maxKm: 5, in: [index])
        XCTAssertEqual(hospitals.first?.place.name, "Toronto General Hospital")
        XCTAssertEqual(hospitals.count, 5)
        let meters = hospitals.map { PlaceDistance.meters(from: atTGH, to: $0.place) }
        XCTAssertEqual(meters, meters.sorted())
        XCTAssertTrue(hospitals.allSatisfy { $0.place.category == "hospital" })

        let pharmacies = Gazetteer.nearest(category: "pharmacy", to: atTGH, limit: 4, maxKm: 5, in: [index])
        XCTAssertEqual(pharmacies.count, 4)
        XCTAssertTrue(pharmacies.allSatisfy { ["pharmacy", "chemist"].contains($0.place.kind) })
        // Drinking water is mapped without names: listed by what it is.
        let water = Gazetteer.nearest(category: "water", to: atTGH, limit: 3, maxKm: 5, in: [index])
        XCTAssertEqual(water.map(\.place.name), ["Drinking water", "Drinking water", "Drinking water"])

        // Typing the category brings up the nearest ones even when their names don't match.
        let typed = Gazetteer.search("pharmacy", near: atTGH, limit: 8, in: [index])
        XCTAssertEqual(typed.first?.category, "pharmacy")
        XCTAssertTrue(typed.prefix(3).contains { $0.name == pharmacies.first?.place.name })
    }

    func testOverviewFixtureMatchesAccentsBothWays() throws {
        let (pack, reader) = try fixture("montreal-overview", overview: true)
        let index = try XCTUnwrap(PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: folder))
        for query in ["montreal", "Montréal", "MONTR"] {
            let first = Gazetteer.search(query, near: nil, limit: 3, in: [index]).first
            XCTAssertEqual(first?.name, "Montreal", query)
            XCTAssertEqual(first?.kind, "locality", query)
        }
        XCTAssertTrue(Gazetteer.search("college street", near: nil, limit: 3, in: [index]).isEmpty, "overview packs have no streets")
    }

    func testIndexRebuildsWhenThePackChanges() throws {
        let (pack, reader) = try fixture("montreal-overview", overview: true)
        let first = try XCTUnwrap(PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: folder))
        XCTAssertNotNil(PlaceIndex.open(packID: pack.id, bytes: pack.bytes, in: folder))
        var changed = pack
        changed.bytes += 1
        let second = try XCTUnwrap(PlaceIndexBuilder.openOrBuild(pack: changed, reader: reader, folder: folder))
        XCTAssertEqual(second.packBytes, pack.bytes + 1)
        XCTAssertEqual(second.count, first.count)
        XCTAssertNil(PlaceIndex.open(packID: pack.id, bytes: pack.bytes, in: folder), "the old index is gone")
    }

    func testStoppedBuildResumesWhereItLeftOff() throws {
        let (pack, reader) = try fixture("toronto-downtown")
        let fresh = folder.appendingPathComponent("fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        let whole = try XCTUnwrap(PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: fresh))

        let checks = PlaceTestCounter()
        var options = PlaceIndexBuilder.Options()
        options.batch = 1
        options.shouldStop = { checks.next() > 3 }
        XCTAssertNil(PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: folder, options: options))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(pack.id).building.sqlite").path))
        XCTAssertNil(PlaceIndex.open(packID: pack.id, bytes: pack.bytes, in: folder))

        let progress = PlaceTestCounter()
        options.shouldStop = { false }
        options.progress = { _ in _ = progress.next() }
        let resumed = try XCTUnwrap(PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: folder, options: options))
        XCTAssertEqual(resumed.count, whole.count)
        XCTAssertGreaterThan(progress.value, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(pack.id).building.sqlite").path))
    }

    @MainActor
    func testGazetteerIndexesInTheBackgroundAndForgetsRemovedPacks() async throws {
        let (toronto, torontoReader) = try fixture("toronto-downtown")
        let (montreal, montrealReader) = try fixture("montreal-overview", overview: true)
        let gazetteer = Gazetteer(folder: folder)
        gazetteer.index(packs: [toronto, montreal], readers: [toronto.id: torontoReader, montreal.id: montrealReader])
        XCTAssertTrue(gazetteer.indexing)
        await gazetteer.indexed()
        XCTAssertFalse(gazetteer.indexing)
        XCTAssertEqual(gazetteer.progress, 1)
        XCTAssertGreaterThan(gazetteer.count, 1000)
        XCTAssertEqual(gazetteer.categories.count, PlaceCategory.all.count)

        let cityHall = (lon: -79.3832, lat: 43.6532)
        let results = await gazetteer.search("toronto general", near: cityHall, limit: 5)
        XCTAssertEqual(results.first?.name, "Toronto General Hospital")
        let montrealHits = await gazetteer.search("montréal", near: cityHall, limit: 5)
        XCTAssertEqual(montrealHits.first?.name, "Montreal")
        let fuel = await gazetteer.nearest(category: "fuel", to: cityHall, limit: 1)
        XCTAssertEqual(fuel.first?.category, "fuel")

        // Next launch: indexed packs open from disk, and the index of a pack that's no longer
        // installed (Montréal here) is tidied away.
        let montrealCount = try XCTUnwrap(PlaceIndex.open(packID: montreal.id, bytes: montreal.bytes, in: folder)).count
        let again = Gazetteer(folder: folder)
        again.index(packs: [toronto], readers: [toronto.id: torontoReader])
        await again.indexed()
        XCTAssertEqual(again.count, gazetteer.count - montrealCount)
        let montrealFile = PlaceIndex.file(packID: montreal.id, in: folder).path
        for _ in 0..<30 where FileManager.default.fileExists(atPath: montrealFile) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: montrealFile))

        // Removing a pack deletes its index at once.
        gazetteer.forget(packID: toronto.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: PlaceIndex.file(packID: toronto.id, in: folder).path))
        let gone = await gazetteer.search("toronto general", near: cityHall, limit: 5)
        XCTAssertNotEqual(gone.first?.name, "Toronto General Hospital")
    }

    // MARK: Speed

    /// Prints `MAP-INDEX-TIMING` lines; the bound is loose because tests run in Debug.
    func testQueriesStayFastOnAHalfMillionPlaces() throws {
        var rng = SeededRandom(seed: 7)
        let words = [
            "maple", "king", "queen", "main", "lake", "park", "church", "mill", "river", "pine", "oak", "station", "bay", "hill",
            "college", "bloor", "dundas", "yonge", "spadina", "bathurst", "victoria", "albert", "george", "elm", "cedar",
            "north", "south", "east", "west", "harbour", "bridge", "garden", "market", "school", "union", "grand", "royal",
        ]
        let kinds: [(String, MapPlace.Group, String?)] = [
            ("street", .street, nil), ("pharmacy", .poi, "pharmacy"), ("restaurant", .poi, "food"), ("lake", .water, nil),
            ("neighbourhood", .place, nil), ("hospital", .poi, "hospital"), ("fuel", .poi, "fuel"), ("cafe", .poi, "food"),
        ]
        let suffixes = ["Street", "Road", "Avenue", "Pharmacy", "Cafe", "Lake", "Park", ""]
        var records: [PlaceRecord] = []
        records.reserveCapacity(500_000)
        for i in 0..<500_000 {
            let n = Int.random(in: 1...3, using: &rng)
            let name = ((0..<n).map { _ in words.randomElement(using: &rng)!.capitalized } + [suffixes[i % suffixes.count]])
                .joined(separator: " ").trimmingCharacters(in: .whitespaces)
            let kind = kinds[i % kinds.count]
            records.append(
                PlaceRecord(
                    name: name, alt: nil, group: kind.1, kind: kind.0, category: kind.2, lon: -84 + Double.random(in: 0..<10, using: &rng),
                    lat: 41.7 + Double.random(in: 0..<5, using: &rng), rank: Double.random(in: 0..<200, using: &rng), population: nil,
                    near: "Somewhere", bounds: nil))
        }
        var start = Date()
        try PlaceIndex.write(records, packID: "bench", bytes: 1, in: folder)
        print("MAP-INDEX-TIMING write 500000 rows: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        let index = try XCTUnwrap(PlaceIndex.open(packID: "bench", bytes: 1, in: folder))
        XCTAssertEqual(index.count, 500_000)

        let near = (lon: -79.38, lat: 43.65)
        var worst = 0.0
        for query in ["s", "st", "ma", "main", "main st", "park", "lake s", "pharmacy", "q k m", "zzz", "college street"] {
            var times: [Double] = []
            for _ in 0..<5 {
                start = Date()
                _ = Gazetteer.search(query, near: near, limit: 10, in: [index])
                times.append(Date().timeIntervalSince(start) * 1000)
            }
            let median = times.sorted()[2]
            worst = max(worst, median)
            print("MAP-INDEX-TIMING query \"\(query)\": median \(String(format: "%.1f", median)) ms")
        }
        for category in ["pharmacy", "food", "hospital"] {
            start = Date()
            let found = Gazetteer.nearest(category: category, to: near, limit: 10, maxKm: 50, in: [index])
            let ms = Date().timeIntervalSince(start) * 1000
            worst = max(worst, ms)
            print("MAP-INDEX-TIMING nearest \(category): \(String(format: "%.1f", ms)) ms, \(found.count) found")
        }
        XCTAssertLessThan(worst, 150)
    }

    // MARK: Helpers

    private func fixture(_ name: String, overview: Bool = false) throws -> (MapPack, PMTilesReader) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("fixtures/maps/\(name).pmtiles")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path), "fixture missing")
        let reader = try PMTilesReader(url: url)
        let h = reader.header
        let pack = MapPack(
            id: name, name: name, file: url, bytes: Int64(reader.fileSize), bounds: [h.minLon, h.minLat, h.maxLon, h.maxLat],
            minZoom: Int(h.minZoom), maxZoom: Int(h.maxZoom), isOverview: overview)
        return (pack, reader)
    }
}

/// Counts calls from any thread.
private final class PlaceTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

/// Repeatable random numbers (SplitMix64).
private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Writes PMTiles files for tests: uncompressed tiles, any directory (split into leaves when big).
private enum TestPack {
    static func write(entries: [PMTiles.Entry], data: Data, maxZoom: UInt8, to url: URL) throws {
        let (root, leaves) = PMTiles.buildDirectories(entries)
        var h = PMTiles.Header()
        h.rootOffset = UInt64(PMTiles.headerLength)
        h.rootLength = UInt64(root.count)
        h.metadataOffset = h.rootOffset + h.rootLength
        h.leafOffset = h.metadataOffset
        h.leafLength = UInt64(leaves.count)
        h.dataOffset = h.leafOffset + h.leafLength
        h.dataLength = UInt64(data.count)
        h.addressedTiles = UInt64(entries.count)
        h.tileEntries = UInt64(entries.count)
        h.tileContents = UInt64(entries.count)
        h.internalCompression = .none
        h.tileCompression = .none
        h.maxZoom = maxZoom
        var file = h.encoded()
        file.append(root)
        file.append(leaves)
        file.append(data)
        try file.write(to: url)
    }
}

/// A small Mapbox Vector Tile writer for tests: points and lines.
private enum TestTile {
    enum Value { case string(String), int(Int64) }

    enum Feature {
        case point([String: Value], Int, Int)
        case line([String: Value], [(Int, Int)])
    }

    static func tile(_ layers: [Data]) -> Data {
        var out = Data()
        for layer in layers { bytes(3, layer, into: &out) }
        return out
    }

    static func layer(_ name: String, _ features: [Feature]) -> Data {
        var keys: [String] = []
        var values: [String] = []
        var encodedValues: [Data] = []
        var out = Data()
        varint(15, 2, into: &out)
        bytes(1, Data(name.utf8), into: &out)
        for feature in features {
            let props: [String: Value]
            let type: UInt64
            var geometry: [UInt64]
            switch feature {
            case .point(let p, let x, let y):
                (props, type, geometry) = (p, 1, [9, zigzag(x), zigzag(y)])
            case .line(let p, let points):
                props = p
                type = 2
                geometry = [9, zigzag(points[0].0), zigzag(points[0].1), UInt64(2 | ((points.count - 1) << 3))]
                for i in 1..<points.count {
                    geometry += [zigzag(points[i].0 - points[i - 1].0), zigzag(points[i].1 - points[i - 1].1)]
                }
            }
            var tags: [UInt64] = []
            for (k, v) in props.sorted(by: { $0.key < $1.key }) {
                if !keys.contains(k) { keys.append(k) }
                let id: String
                var value = Data()
                switch v {
                case .string(let s):
                    id = "s:" + s
                    bytes(1, Data(s.utf8), into: &value)
                case .int(let i):
                    id = "i:\(i)"
                    varint(4, UInt64(bitPattern: i), into: &value)
                }
                if !values.contains(id) {
                    values.append(id)
                    encodedValues.append(value)
                }
                tags += [UInt64(keys.firstIndex(of: k)!), UInt64(values.firstIndex(of: id)!)]
            }
            var encoded = Data()
            bytes(2, packed(tags), into: &encoded)
            varint(3, type, into: &encoded)
            bytes(4, packed(geometry), into: &encoded)
            bytes(2, encoded, into: &out)
        }
        for k in keys { bytes(3, Data(k.utf8), into: &out) }
        for v in encodedValues { bytes(4, v, into: &out) }
        varint(5, 4096, into: &out)
        return out
    }

    private static func zigzag(_ v: Int) -> UInt64 { UInt64(bitPattern: Int64((v << 1) ^ (v >> 63))) }

    private static func packed(_ values: [UInt64]) -> Data {
        var out = Data()
        for v in values { raw(v, into: &out) }
        return out
    }

    private static func raw(_ value: UInt64, into out: inout Data) {
        var v = value
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
    }

    private static func varint(_ field: UInt64, _ value: UInt64, into out: inout Data) {
        raw(field << 3, into: &out)
        raw(value, into: &out)
    }

    private static func bytes(_ field: UInt64, _ data: Data, into out: inout Data) {
        raw(field << 3 | 2, into: &out)
        raw(UInt64(data.count), into: &out)
        out.append(data)
    }
}
