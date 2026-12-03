import XCTest

@testable import Almanac

/// Map search beyond the index: links to places in answers, recent searches, how results are
/// grouped and measured, and the search panel's states.
final class MapSearchTests: XCTestCase {
    private let toronto = MapPlace(
        name: "Toronto General Hospital", kind: "hospital", lon: -79.3882, lat: 43.6586, rank: 150, group: .poi,
        category: "hospital", near: "Toronto")
    private let college = MapPlace(
        name: "College Street", kind: "street", lon: -79.40, lat: 43.6585, rank: 80, group: .street, near: "Toronto",
        bounds: [-79.42, 43.655, -79.38, 43.662])
    private let city = MapPlace(name: "Toronto", kind: "locality", lon: -79.3832, lat: 43.6532, rank: 300, population: 2_700_000)
    private let canada = Locale(identifier: "en_CA")

    // MARK: Links to places

    func testMapLinksRoundTrip() throws {
        let link = MapLink(lat: 43.65863, lon: -79.38821, name: "St. Michael's Hospital (Bond St)")
        XCTAssertEqual(
            link.url.absoluteString, "almanac://map?lat=43.65863&lon=-79.38821&name=St.%20Michael%27s%20Hospital%20%28Bond%20St%29")
        let parsed = try XCTUnwrap(MapLink(url: link.url))
        XCTAssertEqual(parsed.name, "St. Michael's Hospital (Bond St)")
        XCTAssertEqual(parsed.lat, 43.65863, accuracy: 1e-9)
        XCTAssertEqual(parsed.lon, -79.38821, accuracy: 1e-9)
        XCTAssertEqual(
            MapLink(lat: 45.5, lon: -73.56, name: "Montréal").markdown, "[Montréal](almanac://map?lat=45.50000&lon=-73.56000&name=Montr%C3%A9al)")
        XCTAssertEqual(MapLink(lat: 1, lon: 2, name: "[A] B").markdown, "[A B](almanac://map?lat=1.00000&lon=2.00000&name=%5BA%5D%20B)")
        XCTAssertNotNil(MapLink(url: URL(string: "ALMANAC://MAP/?lat=-90&lon=180")!), "scheme and host in any case, no name")
        XCTAssertEqual(MapLink(url: URL(string: "almanac://map?lat=1&lon=2")!)?.name, "")
    }

    func testOnlyTheExactMapLinkShapeParses() {
        let rejected = [
            "almanac://tiles/1/2/3", "almanac://settings?lat=1&lon=2", "almanac://map", "almanac://map?lat=1",
            "almanac://map?lat=91&lon=0", "almanac://map?lat=0&lon=180.5", "almanac://map?lat=1e1&lon=2", "almanac://map?lat=nan&lon=2",
            "almanac://map?lat=inf&lon=2", "almanac://map?lat=0x10&lon=2", "almanac://map?lat=%201&lon=2", "almanac://map?lat=1&lon=2&lat=3",
            "almanac://map?lat=1&lon=2&zoom=3", "almanac://map?lat=1&lon=2&name=a&name=b", "almanac://map/elsewhere?lat=1&lon=2",
            "almanac://map?lat=1&lon=2#x", "almanac://user@map?lat=1&lon=2", "almanac://map:8080?lat=1&lon=2", "almanac-map://map?lat=1&lon=2",
            "file:///etc/passwd", "javascript:alert(1)", "zim://content/A/Page", "https://example.org/map?lat=1&lon=2",
            "almanac://map?lat=1.12345678901&lon=2", "almanac://map?lat=+1&lon=2",
        ]
        for text in rejected {
            guard let url = URL(string: text) else { continue }
            XCTAssertNil(MapLink(url: url), text)
        }
    }

    func testMapLinkNamesAreOneShortLine() throws {
        let long = String(repeating: "Hospital ", count: 30)
        let link = try XCTUnwrap(MapLink(url: MapLink(lat: 1, lon: 2, name: long).url))
        XCTAssertEqual(link.name.count, MapLink.maxNameLength)
        XCTAssertTrue(link.name.hasSuffix("…"))
        let control = try XCTUnwrap(MapLink(url: URL(string: "almanac://map?lat=1&lon=2&name=A%0A%0Db%09%20%20c")!))
        XCTAssertEqual(control.name, "A b c")
    }

    // MARK: Recent searches

    func testRecentsKeepTheNewestEightOnce() {
        var list: [RecentMapSearches.Entry] = []
        for i in 0..<10 {
            list = RecentMapSearches.adding(.place(MapPlace(name: "P\(i)", kind: "park", lon: Double(i), lat: 0, rank: 0, group: .poi)), to: list)
        }
        XCTAssertEqual(list.count, RecentMapSearches.limit)
        XCTAssertEqual(list.first, .place(MapPlace(name: "P9", kind: "park", lon: 9, lat: 0, rank: 0, group: .poi)))
        list = RecentMapSearches.adding(.category("pharmacy"), to: list)
        list = RecentMapSearches.adding(.place(toronto), to: list)
        list = RecentMapSearches.adding(.category("pharmacy"), to: list)
        XCTAssertEqual(list.prefix(2), [.category("pharmacy"), .place(toronto)])
        XCTAssertEqual(list.filter { $0 == .category("pharmacy") }.count, 1)

        // The same hospital from the world map and the region, a few metres apart, counts once.
        var again = toronto
        again.lat += 0.0003
        again.rank = 90
        list = RecentMapSearches.adding(.place(again), to: list)
        XCTAssertEqual(list.filter { if case .place(let p) = $0 { p.name == toronto.name } else { false } }.count, 1)
        XCTAssertEqual(list.first, .place(again))
    }

    func testRecentsSurviveARelaunchAndClear() throws {
        let suite = "almanac.tests.map-recents.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(RecentMapSearches.load(from: defaults), [])
        let list: [RecentMapSearches.Entry] = [.place(college), .category("fuel"), .category("gone")]
        RecentMapSearches.save(list, to: defaults)
        let loaded = RecentMapSearches.load(from: defaults)
        XCTAssertEqual(loaded, list)
        XCTAssertEqual(loaded.compactMap(\.result).map(\.id), ["p:" + college.id, "c:fuel"], "an unknown category is skipped")
        RecentMapSearches.save([], to: defaults)
        XCTAssertNil(defaults.data(forKey: RecentMapSearches.key))
        defaults.set(Data("not json".utf8), forKey: RecentMapSearches.key)
        XCTAssertEqual(RecentMapSearches.load(from: defaults), [])
        XCTAssertNil(RecentMapSearches.Entry(.article(ArticlePin(archiveID: "w", path: "A/T", title: "T", lat: 0, lon: 0))))
    }

    // MARK: Results

    func testResultsGroupByTheBestResultsTypeThenArticles() {
        let pin = ArticlePin(archiveID: "w", path: "A/Toronto", title: "Toronto", lat: 43.65, lon: -79.38)
        let sections = MapResultSection.sections(places: [city, college, toronto, city.with(name: "Toronto Island")], articles: [pin])
        XCTAssertEqual(sections.map(\.title), ["Places", "Streets", "Points of interest", "Library"])
        XCTAssertEqual(sections[0].rows, [.place(city), .place(city.with(name: "Toronto Island"))])
        XCTAssertEqual(
            MapResultSection.rows(sections).map(\.id),
            ["p:" + city.id, "p:" + city.with(name: "Toronto Island").id, "p:" + college.id, "p:" + toronto.id, "a:w|A/Toronto"])
        XCTAssertEqual(MapResultSection.sections(places: [], articles: []), [])
    }

    func testDistancesReadFromWhereTheSearchWasMade() {
        let centre = MapAnchor(lon: city.lon, lat: city.lat, name: nil)
        XCTAssertEqual(centre.distanceNote(to: toronto, locale: canada), "700 m from the map's centre")
        XCTAssertNil(centre.distanceNote(to: city, locale: canada), "not from itself")
        // To the nearest part of a street.
        XCTAssertEqual(centre.meters(to: college), PlaceDistance.meters(from: centre.point, to: (-79.3832, 43.6550)), accuracy: 1)
        let fromTGH = MapAnchor(lon: toronto.lon, lat: toronto.lat, name: toronto.name)
        XCTAssertEqual(fromTGH.distanceNote(to: city, locale: canada), "700 m from Toronto General Hospital")
        XCTAssertEqual(MapNearby(category: PlaceCategory.with(id: "fuel")!, anchor: fromTGH).subtitle, "Near Toronto General Hospital")
        XCTAssertEqual(MapNearby(category: PlaceCategory.with(id: "fuel")!, anchor: centre).subtitle, "Nearest to the map's centre")
    }

    func testThePanelFollowsTheFieldAndTheCategoryList() {
        XCTAssertEqual(MapSearchPanel.of(query: "", focused: false, nearby: false, hasSuggestions: true), .none)
        XCTAssertEqual(MapSearchPanel.of(query: "", focused: true, nearby: false, hasSuggestions: true), .suggestions)
        XCTAssertEqual(MapSearchPanel.of(query: "  ", focused: true, nearby: false, hasSuggestions: false), .none, "nothing to suggest")
        XCTAssertEqual(MapSearchPanel.of(query: "tor", focused: false, nearby: false, hasSuggestions: true), .results, "results stay unfocused")
        XCTAssertEqual(MapSearchPanel.of(query: "Pharmacies", focused: true, nearby: true, hasSuggestions: true), .nearby)
    }

    func testShortcutsAreTheCategoriesWithPlacesInTheirOrder() {
        let available = ["food", "toilets", "hospital", "fuel"].compactMap(PlaceCategory.with(id:))
        XCTAssertEqual(PlaceCategory.shortcuts(from: available).map(\.id), ["hospital", "fuel", "toilets", "food"])
        XCTAssertEqual(PlaceCategory.shortcuts(from: PlaceCategory.all).count, 8)
        XCTAssertEqual(Set(PlaceCategory.shortcutOrder), Set(PlaceCategory.all.map(\.id)), "every category has a place in the order")
        let tints = Set(PlaceCategory.all.map(\.tint))
        XCTAssertTrue(tints.isSubset(of: ["medical", "safety", "water", "food", "transit", "landmark"]), "colours style.js draws")
    }

    func testClickedLabelsMatchTheirIndexedPlace() {
        let clicked = MapPlace(name: "toronto general hospital", kind: "hospital", lon: -79.3880, lat: 43.6590, rank: 0)
        var far = toronto
        far.lat += 0.5
        XCTAssertEqual(MapPlaceMatch.indexed(clicked, among: [far, college, toronto]), toronto)
        XCTAssertNil(MapPlaceMatch.indexed(clicked, among: [far, college]))
    }

    func testQuestionsAndCoordinates() {
        XCTAssertEqual(MapQuestion.text(for: .place(college)), "Tell me about College Street in Toronto.")
        XCTAssertEqual(MapQuestion.text(for: .place(city.with(near: "Toronto"))), "Tell me about Toronto.")
        XCTAssertEqual(MapCoordinates.display(lat: 43.6586, lon: -79.3882), "43.6586° N, 79.3882° W")
        XCTAssertEqual(MapCoordinates.display(lat: -33.8688, lon: 151.2093), "33.8688° S, 151.2093° E")
        XCTAssertEqual(MapCoordinates.copyable(lat: 43.6586, lon: -79.3882), "43.65860, -79.38820")
    }
}

extension MapPlace {
    fileprivate func with(name: String? = nil, near: String? = nil) -> MapPlace {
        var copy = self
        if let name { copy.name = name }
        if let near { copy.near = near }
        return copy
    }
}
