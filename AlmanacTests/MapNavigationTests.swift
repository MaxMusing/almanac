import XCTest

@testable import Almanac

/// The Map as its own page beside the sidebar: which page shows, what the menus act on, and the
/// Map page's "Get maps for your area".
@MainActor
final class MainNavigationTests: XCTestCase {
    func testLaunchShowsTheConversation() {
        XCTAssertEqual(MainNavigation().destination, .chat, "a relaunch starts on chat, as before")
    }

    func testSidebarPagesAndBackToChat() {
        var nav = MainNavigation()
        nav.show(.library)
        XCTAssertEqual(nav.destination, .library)
        nav.show(.map)
        XCTAssertEqual(nav.destination, .map)
        nav.show(.map)
        XCTAssertEqual(nav.destination, .map, "showing the page that's up keeps it")
        // Picking a thread, a new chat, or asking about an article.
        nav.showChat()
        XCTAssertEqual(nav.destination, .chat)
        nav.show(.library)
        nav.showChat()
        XCTAssertEqual(nav.destination, .chat)
    }

    func testOnlyTheLibraryHasBackAndForward() {
        XCTAssertTrue(MainDestination.library.usesLibraryHistory)
        XCTAssertFalse(MainDestination.map.usesLibraryHistory)
        XCTAssertFalse(MainDestination.chat.usesLibraryHistory)
    }

    func testTheLibraryKeepsItsHistoryWhileOtherPagesShow() {
        let browser = LibraryBrowser()
        browser.resetForTour()
        var nav = MainNavigation()
        nav.show(.library)
        browser.search("water")
        XCTAssertEqual(browser.route, .search("water"))
        XCTAssertTrue(browser.canGoBack)

        // Off to the Map: Back isn't the Library's to take there, and nothing is added to its history.
        nav.show(.map)
        XCTAssertFalse(nav.destination.usesLibraryHistory && browser.canGoBack)
        XCTAssertEqual(browser.entries.count, 2)

        // A thread, then the Library again: where it was, with the same history.
        nav.showChat()
        nav.show(.library)
        XCTAssertEqual(browser.route, .search("water"))
        XCTAssertTrue(nav.destination.usesLibraryHistory && browser.canGoBack)
        browser.back()
        XCTAssertEqual(browser.route, .home)
        XCTAssertTrue(browser.canGoForward)
    }

    func testFindCommandFollowsThePage() {
        XCTAssertEqual(FindCommand.on(.library, readingArticle: true, mapHasPacks: true), .findInArticle)
        XCTAssertNil(FindCommand.on(.library, readingArticle: false, mapHasPacks: true), "Library home: nothing to find")
        XCTAssertEqual(FindCommand.on(.map, readingArticle: true, mapHasPacks: true), .searchMap)
        XCTAssertNil(FindCommand.on(.map, readingArticle: false, mapHasPacks: false), "no map yet: no search field")
        XCTAssertNil(FindCommand.on(.chat, readingArticle: true, mapHasPacks: true))
        XCTAssertEqual(FindCommand.findInArticle.title, "Find in Article…")
        XCTAssertEqual(FindCommand.searchMap.title, "Search Map")
    }
}

@MainActor
final class MapStarterTests: XCTestCase {
    private let catalog = CatalogStore.bundled()

    private func item(_ id: String) throws -> CatalogLibraryItem {
        try XCTUnwrap(catalog.library.first { $0.id == id })
    }

    func testGetsTheWorldThenTheSuggestedRegion() throws {
        let region = ContentSuggestion.mapRegion(in: catalog, timeZone: "America/Toronto", region: "CA")
        let packs = try XCTUnwrap(MapStarter.packs(in: catalog, region: region))
        XCTAssertEqual(packs.map(\.id), ["map-world", "map-ontario"], "what onboarding's recommended Library gets, in its order")
    }

    func testNoRegionMeansChoosing() throws {
        // The suggestion falls back to the world map when the Mac's settings don't say where it is.
        let world = ContentSuggestion.mapRegion(in: catalog, timeZone: "Etc/UTC", region: nil)
        XCTAssertEqual(world?.id, "map-world")
        XCTAssertNil(MapStarter.packs(in: catalog, region: world))
        XCTAssertNil(MapStarter.packs(in: catalog, region: nil))
        XCTAssertNil(MapStarter.packs(in: catalog, region: try item("wikimed")), "only a map pack is a region")
    }

    func testBytesSkipPacksOnThisMac() throws {
        let world = try item("map-world")
        let ontario = try item("map-ontario")
        let both = MapStarter.bytes(of: [world, ontario]) { _ in false }
        XCTAssertEqual(both, (world.bytes ?? 0) + (ontario.bytes ?? 0))
        XCTAssertEqual(MapStarter.bytes(of: [world, ontario]) { $0.id == "map-world" }, ontario.bytes)
    }

    func testSummaryAndSpace() throws {
        let world = try item("map-world")
        let ontario = try item("map-ontario")
        let size = Format.bytes(1_200_000_000)
        XCTAssertEqual(MapStarter.summary(of: [world, ontario], bytes: 1_200_000_000), "World map and Southern Ontario · \(size)")
        XCTAssertEqual(MapStarter.summary(of: [ontario], bytes: 0), "Southern Ontario")
        XCTAssertNil(MapStarter.spaceNote(bytes: 1_000, freeBytes: 1_000))
        let note = try XCTUnwrap(MapStarter.spaceNote(bytes: 2_000_000_000, freeBytes: 500_000_000))
        XCTAssertEqual(note, "These maps need \(Format.bytes(2_000_000_000)). This Mac has \(Format.bytes(500_000_000)) free.")
        XCTAssertNotNil(MapStarter.spaceNote(bytes: 1, freeBytes: -5), "a negative reading never shows as negative")
    }

    func testStartViewCentresOnTheRegion() throws {
        let start = try XCTUnwrap(MapStarter.startView(for: try item("map-ontario")))
        XCTAssertEqual(start.lon, (-84.8 + -74.32) / 2, accuracy: 0.001)
        XCTAssertEqual(start.lat, (41.66 + 46.6) / 2, accuracy: 0.001)
        XCTAssertEqual(start.zoom, log2(360 / 10.48) + 0.6, accuracy: 0.01)
        // The whole world zooms out no further than 3.
        XCTAssertEqual(try XCTUnwrap(MapStarter.startView(for: try item("map-world"))).zoom, 3)
        XCTAssertNil(MapStarter.startView(for: try item("wikimed")))
    }

    func testEveryRegionTheStarterCanPickHasAStartView() {
        for pack in MapRegions.packs(in: catalog) where pack.map?.region != nil {
            XCTAssertNotNil(MapStarter.startView(for: pack), pack.id)
        }
    }

    // MARK: Phase

    private let mapIDs: Set<String> = ["map-world", "map-ontario"]

    private func download(_ id: String, _ state: DownloadGroup.State, done: Int64 = 40, error: String? = nil) -> ItemDownload {
        ItemDownload(
            id: id, title: id == "map-world" ? "World map" : "Southern Ontario map", state: state, totalBytes: 100,
            downloadedBytes: done, groupIDs: [id], error: error)
    }

    func testNothingGoingOffersTheButton() {
        XCTAssertEqual(MapStarter.phase(items: [], queued: [], mapIDs: mapIDs, timeLeft: nil), .start)
        // Other downloads don't count.
        let wiki = ItemDownload(id: "wikimed", title: "WikiMed", state: .running, totalBytes: 10, downloadedBytes: 1, groupIDs: ["wikimed"])
        XCTAssertEqual(MapStarter.phase(items: [wiki], queued: ["wikipedia"], mapIDs: mapIDs, timeLeft: nil), .start)
        // A finished pack lingering as done isn't on its way.
        XCTAssertEqual(MapStarter.phase(items: [download("map-world", .done, done: 100)], queued: [], mapIDs: mapIDs, timeLeft: nil), .start)
    }

    func testWaitingItsTurn() {
        XCTAssertEqual(MapStarter.phase(items: [], queued: ["wikimed", "map-ontario"], mapIDs: mapIDs, timeLeft: nil), .queued)
    }

    func testDownloadingShowsOneProgress() {
        let phase = MapStarter.phase(
            items: [download("map-world", .running)], queued: ["map-world", "map-ontario"], mapIDs: mapIDs, timeLeft: "About 2 min left")
        guard case .downloading(let summary) = phase else { return XCTFail("\(phase)") }
        XCTAssertEqual(summary.fraction, 0.4, accuracy: 0.001)
        XCTAssertEqual(summary.groupIDs, ["map-world"])
        XCTAssertFalse(summary.paused)
        XCTAssertTrue(summary.detail.hasSuffix("About 2 min left"), summary.detail)
        XCTAssertEqual(phase.step, 2)
    }

    func testPausedKeepsItsProgress() {
        let phase = MapStarter.phase(items: [download("map-ontario", .paused)], queued: [], mapIDs: mapIDs, timeLeft: nil)
        guard case .downloading(let summary) = phase else { return XCTFail("\(phase)") }
        XCTAssertTrue(summary.paused)
        XCTAssertTrue(summary.detail.hasPrefix("Paused"), summary.detail)
    }

    func testFailedOffersRetry() {
        let failed = download("map-world", .failed, error: "This Mac is out of space. Free some up and try again.")
        let phase = MapStarter.phase(items: [failed], queued: [], mapIDs: mapIDs, timeLeft: nil)
        guard case .failed(let summary) = phase else { return XCTFail("\(phase)") }
        XCTAssertEqual(summary.groupIDs, ["map-world"])
        XCTAssertTrue(summary.detail.contains("out of space"), summary.detail)
        XCTAssertEqual(phase.step, 3)
        // Another pack still going wins: the failure waits for Retry in the list.
        let both = MapStarter.phase(items: [failed, download("map-ontario", .running)], queued: [], mapIDs: mapIDs, timeLeft: nil)
        XCTAssertEqual(both.step, 2)
    }
}

final class LibraryQueuePutFirstTests: XCTestCase {
    private typealias Entry = LibraryQueue.Entry

    func testMapsGoAheadOfWhatHasntStarted() {
        var queue = LibraryQueue(entries: [Entry(id: "wikimed"), Entry(id: "wikipedia", variant: "text")])
        var going: Set<String> = []
        var done: Set<String> = []
        func next() -> LibraryQueue.Step { queue.next(isDone: { done.contains($0.id) }, isUnfinished: { going.contains($0.id) }) }

        XCTAssertEqual(next(), .start(Entry(id: "wikimed")))
        going.insert("wikimed")

        queue.putFirst([Entry(id: "map-world"), Entry(id: "map-ontario")])
        XCTAssertEqual(queue.entries.map(\.id), ["map-world", "map-ontario", "wikimed", "wikipedia"])
        // The world map starts now, beside WikiMed, which keeps going.
        XCTAssertEqual(next(), .start(Entry(id: "map-world")))
        going.insert("map-world")
        XCTAssertEqual(next(), .wait)

        // The world map is in: the region is next, then the queue waits on WikiMed again.
        going.remove("map-world")
        done.insert("map-world")
        queue.remove("map-world")
        XCTAssertEqual(next(), .start(Entry(id: "map-ontario")))
        going.insert("map-ontario")
        queue.remove("map-ontario")
        going.remove("map-ontario")
        XCTAssertEqual(next(), .wait, "WikiMed is still downloading")
        going.remove("wikimed")
        queue.remove("wikimed")
        XCTAssertEqual(next(), .start(Entry(id: "wikipedia", variant: "text")))
    }

    func testOneAlreadyQueuedMovesUpInsteadOfTwice() {
        var queue = LibraryQueue(entries: [Entry(id: "a"), Entry(id: "map-ontario")])
        queue.putFirst([Entry(id: "map-world"), Entry(id: "map-ontario"), Entry(id: "map-world")])
        XCTAssertEqual(queue.entries.map(\.id), ["map-world", "map-ontario", "a"])
    }

    func testIntoAnEmptyQueue() {
        var queue = LibraryQueue()
        queue.putFirst([Entry(id: "map-world"), Entry(id: "map-ontario")])
        XCTAssertEqual(queue.next(isDone: { _ in false }, isUnfinished: { _ in false }), .start(Entry(id: "map-world")))
    }
}
