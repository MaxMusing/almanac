import XCTest

@testable import Almanac

/// The Map as its own page beside the sidebar: which page shows and what the menus act on.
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
