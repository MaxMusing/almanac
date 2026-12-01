import WebKit
import XCTest

@testable import Almanac

final class LibraryPageTests: XCTestCase {
    private let archive = "wikipedia_en_100_full_2026-11"

    private func url(_ path: String, fragment: String? = nil) -> URL {
        var parts = URLComponents(url: ZimSchemeHandler.url(archiveID: archive, path: path)!, resolvingAgainstBaseURL: false)!
        parts.fragment = fragment
        return parts.url!
    }

    private func ref(_ path: String) -> ArticleRef {
        ArticleRef(archiveID: archive, path: path, title: path)
    }

    func testArticleURLsRoundTrip() {
        for path in ["Bird", "Suffolk_County_(New_York)", "Côte_d'Ivoire", "A,_B", "AC/DC", "100%_pure"] {
            let shown = ArticleRenderer.article(from: url(path))
            XCTAssertEqual(shown?.archiveID, archive)
            XCTAssertEqual(shown?.path, path, "\(path) doesn't survive its URL")
        }
    }

    /// Paths are decoded once: an image named with a literal %2C must not turn into a comma.
    func testArticlePathsAreDecodedOnce() {
        let image = URL(string: "zim://content/\(archive)/_assets_/Flag%252C_old.svg")!
        XCTAssertEqual(ArticleRenderer.article(from: image)?.path, "_assets_/Flag%2C_old.svg")
    }

    func testURLShowsIgnoresFragment() {
        XCTAssertTrue(ArticleRenderer.url(url("Bird", fragment: "Anatomy"), shows: archive, "Bird"))
        XCTAssertFalse(ArticleRenderer.url(url("Birds"), shows: archive, "Bird"))
        XCTAssertFalse(ArticleRenderer.url(nil, shows: archive, "Bird"))
    }

    func testCancelledLoadsAreNotFailures() {
        XCTAssertTrue(ArticlePageController.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertTrue(ArticlePageController.isCancellation(NSError(domain: "WebKitErrorDomain", code: 102)))
        XCTAssertFalse(ArticlePageController.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist)))
    }

    func testOutlineParsesThePageScriptsJSON() {
        let json = #"[{"id":"Anatomy","text":"Anatomy","level":2},{"id":"Wings","text":"Wings","level":3},{"text":"no id"}]"#
        let headings = ArticlePageController.headings(fromJSON: json)
        XCTAssertEqual(headings.map(\.id), ["Anatomy", "Wings"])
        XCTAssertEqual(headings.map(\.level), [2, 3])
        XCTAssertEqual(ArticlePageController.headings(fromJSON: nil), [])
        XCTAssertEqual(ArticlePageController.headings(fromJSON: "not json"), [])
    }

    /// The contents column (and so the page's width) only changes when the heading count crosses
    /// the threshold; that's when the page is left to lay out again before it's shown.
    func testContentsColumnNeedsThreeHeadings() {
        let heading = { (i: Int) in ArticlePageController.Heading(id: "h\(i)", text: "H\(i)", level: 2) }
        XCTAssertFalse(ArticlePageController.showsContents([]))
        XCTAssertFalse(ArticlePageController.showsContents((0..<2).map(heading)))
        XCTAssertTrue(ArticlePageController.showsContents((0..<3).map(heading)))
    }

    func testThePageShownLoads() {
        let decision = ArticlePageController.decide(url("Bird"), type: .other, showing: ref("Bird"), requested: true)
        XCTAssertEqual(decision, .allow)
    }

    func testSectionLinksScrollInPlace() {
        let decision = ArticlePageController.decide(
            url("Bird", fragment: "Anatomy"), type: .linkActivated, showing: ref("Bird"), requested: false)
        XCTAssertEqual(decision, .allow)
    }

    func testLinksOpenThroughTheHistory() {
        let decision = ArticlePageController.decide(url("Egg"), type: .linkActivated, showing: ref("Bird"), requested: false)
        XCTAssertEqual(decision, .open(ArticleRef(archiveID: archive, path: "Egg", title: "Egg"), fragment: nil))
    }

    /// A link back to the article itself still counts as a step, like a browser.
    func testLinkToTheSameArticleOpens() {
        let decision = ArticlePageController.decide(url("Bird"), type: .linkActivated, showing: ref("Bird"), requested: false)
        XCTAssertEqual(decision, .open(ArticleRef(archiveID: archive, path: "Bird", title: "Bird"), fragment: nil))
    }

    /// A forwarding page replaces itself, so back doesn't bounce off it.
    func testForwardingPagesReplaceThemselves() {
        let decision = ArticlePageController.decide(
            url("United_States", fragment: "Geography"), type: .other, showing: ref("Lower_48"), requested: false)
        XCTAssertEqual(
            decision,
            .replace(ArticleRef(archiveID: archive, path: "United_States", title: "United States"), fragment: "Geography"))
    }

    /// Opening articles in quick succession: the earlier load comes through after `show` moved on.
    func testReplacedLoadsAreIgnored() {
        let decision = ArticlePageController.decide(url("Animal"), type: .other, showing: ref("Bird"), requested: true)
        XCTAssertEqual(decision, .ignore)
    }

    func testOtherSchemesAreLeftAlone() {
        let decision = ArticlePageController.decide(
            URL(string: "about:blank")!, type: .other, showing: ref("Bird"), requested: false)
        XCTAssertEqual(decision, .allow)
    }

    @MainActor
    func testLoadMonitorRecordsTheLatestOpen() {
        let monitor = ArticleLoadMonitor.shared
        var records: [ArticleLoadMonitor.Record] = []
        let token = monitor.observe { if $0.archiveID == self.archive { records.append($0) } }
        defer { monitor.stopObserving(token) }

        monitor.began(.page, archiveID: archive, path: "Bird")
        monitor.began(.page, archiveID: archive, path: "Egg")
        monitor.ended(.page, archiveID: archive, path: "Bird", outcome: .shown)
        monitor.ended(.page, archiveID: archive, path: "Egg", outcome: .shown)

        XCTAssertEqual(records.map(\.path), ["Bird", "Egg"])
        XCTAssertEqual(records.map(\.outcome), [.superseded, .shown])
    }
}
