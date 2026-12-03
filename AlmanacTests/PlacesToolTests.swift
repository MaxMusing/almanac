import XCTest

@testable import Almanac

/// The `places` agent tool: its arguments, status line, what it tells the model, and a real
/// search on the Toronto fixture.
final class PlacesToolTests: XCTestCase {
    private let toronto = MapPlace(
        name: "Toronto General Hospital", kind: "hospital", lon: -79.3882, lat: 43.6586, rank: 150, group: .poi,
        category: "hospital", near: "Toronto")
    private let college = MapPlace(
        name: "College Street", kind: "street", lon: -79.40, lat: 43.6585, rank: 80, group: .street, near: "Toronto",
        bounds: [-79.42, 43.655, -79.38, 43.662])
    private let city = MapPlace(name: "Toronto", kind: "locality", lon: -79.3832, lat: 43.6532, rank: 300, population: 2_700_000)
    private let canada = Locale(identifier: "en_CA")

    func testPlacesToolReadsItsArgumentsLeniently() {
        XCTAssertEqual(
            PlacesTool.request(ToolArguments(json: #"{"query": " pharmacy ", "near": "Union Station", "limit": "3"}"#)),
            PlacesTool.Request(query: "pharmacy", near: "Union Station", limit: 3))
        XCTAssertEqual(PlacesTool.request(ToolArguments(json: #"{"query": "fuel", "near": "", "limit": 99}"#)).limit, 10)
        XCTAssertEqual(PlacesTool.request(ToolArguments(json: #"{"queries": ["hospital"]}"#)), PlacesTool.Request(query: "hospital", near: nil, limit: 5))
        XCTAssertEqual(PlacesTool.category(named: "gas station")?.id, "fuel")
        XCTAssertEqual(PlacesTool.category(named: "Pharmacies")?.id, "pharmacy")
        XCTAssertNil(PlacesTool.category(named: "pharm"), "a word only started is a name search")
        XCTAssertNil(PlacesTool.category(named: "Union Station"))

        let tool = PlacesTool(indexes: [], centre: (-79.38, 43.65))
        let ledger = SourceLedger()
        XCTAssertEqual(tool.spec.name, "places")
        XCTAssertEqual(
            tool.status(for: ToolArguments(json: #"{"query": "pharmacy", "near": "Toronto"}"#), ledger: ledger), "Looking for pharmacies near Toronto")
        XCTAssertEqual(tool.status(for: ToolArguments(json: #"{"query": "Union Station"}"#), ledger: ledger), "Looking for “Union Station” on the map")
    }

    func testPlacesToolListsLinksKindsAndStraightLineDistances() {
        let centre = MapAnchor(lon: city.lon, lat: city.lat, name: nil)
        let text = PlacesTool.format(
            [toronto, college], query: "hospital", category: PlaceCategory.with(id: "hospital"), anchor: centre, indexing: false, locale: canada)
        XCTAssertEqual(
            text,
            """
            Hospitals nearest the map's centre (around Toronto):
            1. [Toronto General Hospital](almanac://map?lat=43.65860&lon=-79.38820&name=Toronto%20General%20Hospital) · Hospital · Toronto · 700 m
            2. [College Street](almanac://map?lat=43.65850&lon=-79.40000&name=College%20Street) · Street · Toronto · 200 m
            \(PlacesTool.rules)
            """)
        XCTAssertTrue(PlacesTool.rules.contains("straight-line"))
        XCTAssertTrue(PlacesTool.rules.contains("open"))

        let near = MapAnchor(lon: toronto.lon, lat: toronto.lat, name: "Union Station")
        let none = PlacesTool.format([], query: "shelter", category: PlaceCategory.with(id: "shelter"), anchor: near, indexing: true, locale: canada)
        XCTAssertEqual(
            none, "No shelters on the map within 50 km of Union Station. Some of the map is still being indexed. Say so plainly; don't guess.")
        XCTAssertEqual(
            PlacesTool.format([], query: "Narnia", category: nil, anchor: near, indexing: false, locale: canada),
            "Nothing named “Narnia” on the map. Say so plainly; don't guess.")
        XCTAssertEqual(
            PlacesTool.answer(.init(query: "pharmacy", near: nil, limit: 5), indexes: [], centre: (0, 0), indexing: true, locale: canada),
            "The map's places are still being indexed. Tell the user to try again in a few minutes.")
    }

    func testPlacesToolOnTheTorontoFixture() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-places-tool-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("fixtures/maps/toronto-downtown.pmtiles")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path), "fixture missing")
        let reader = try PMTilesReader(url: url)
        let h = reader.header
        let pack = MapPack(
            id: "toronto-downtown", name: "Toronto", file: url, bytes: Int64(reader.fileSize), bounds: [h.minLon, h.minLat, h.maxLon, h.maxLat],
            minZoom: Int(h.minZoom), maxZoom: Int(h.maxZoom), isOverview: false)
        let index = try XCTUnwrap(PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: folder))

        let available = Gazetteer.categories(withAtLeast: Gazetteer.availableMinimum, in: [index]).map(\.id)
        XCTAssertTrue(available.contains("hospital"))
        XCTAssertTrue(available.contains("pharmacy"))
        XCTAssertTrue(available.contains("water"), "a z15 pack maps drinking water")
        XCTAssertEqual(Gazetteer.categories(withAtLeast: 1, in: []), [])

        let tool = PlacesTool(indexes: [index], centre: (-79.3832, 43.6532), locale: canada)
        let pharmacies = await tool.run(ToolArguments(json: #"{"query": "pharmacy", "near": "Toronto General Hospital", "limit": 3}"#), ledger: SourceLedger())
        let lines = pharmacies.text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, "Pharmacies nearest Toronto General Hospital:")
        XCTAssertEqual(lines.filter { $0.hasPrefix("1. ") || $0.hasPrefix("2. ") || $0.hasPrefix("3. ") }.count, 3)
        for line in lines.dropFirst().prefix(3) {
            let link = try XCTUnwrap(line.range(of: #"\(almanac://map\?[^)]+\)"#, options: .regularExpression))
            let url = try XCTUnwrap(URL(string: String(line[link].dropFirst().dropLast())))
            XCTAssertNotNil(MapLink(url: url), line)
            XCTAssertTrue(line.contains("Pharmacy") || line.contains("Chemist"), line)
        }
        XCTAssertTrue(pharmacies.ledger.sources.isEmpty, "places are linked, not cited")

        let named = await tool.run(ToolArguments(json: #"{"query": "St Michaels Hospital"}"#), ledger: SourceLedger())
        XCTAssertTrue(named.text.contains("1. [St. Michael's Hospital](almanac://map?"), named.text)
        let missing = await tool.run(ToolArguments(json: #"{"query": "pharmacy", "near": "Qwxzv"}"#), ledger: SourceLedger())
        XCTAssertEqual(missing.text, "“Qwxzv” isn't on the map. Try a bigger place nearby, or leave out near.")
    }
}
