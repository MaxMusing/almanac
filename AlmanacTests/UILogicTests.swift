import XCTest

@testable import Almanac

@MainActor
final class UILogicTests: XCTestCase {
    func testMarkdownParsesBlocks() {
        let blocks = MarkdownParser.parse(
            """
            Intro with **bold** [1].

            ### Steps
            1. First
            2. Second
            *   Loose bullet

            | A | B |
            |---|---|
            | 1 | 2 |

            > Note

            ```swift
            let x = 1
            """)
        var kinds: [String] = []
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                XCTAssertEqual(level, 3)
                XCTAssertEqual(text, "Steps")
                kinds.append("h")
            case .paragraph: kinds.append("p")
            case .listItem(_, let marker, let text):
                XCTAssertFalse(text.hasPrefix(" "), "list text keeps leading spaces: \(text)")
                kinds.append(marker == "•" ? "ul" : "ol")
            case .table(let header, let rows):
                XCTAssertEqual(header, ["A", "B"])
                XCTAssertEqual(rows, [["1", "2"]])
                kinds.append("t")
            case .quote: kinds.append("q")
            case .code(let language, let text):
                XCTAssertEqual(language, "swift")
                XCTAssertEqual(text, "let x = 1")
                kinds.append("c")
            case .rule: kinds.append("r")
            }
        }
        XCTAssertEqual(kinds, ["p", "h", "ol", "ol", "ul", "t", "q", "c"])
    }

    func testMarkdownLinksOnlyForWebAndMail() {
        func links(_ text: String) -> [URL] {
            MarkdownInline.attributed(text).runs.compactMap { $0.link }
        }
        for blocked in [
            "[x](file:///Applications/Calculator.app)", "[x](ssh://host.example/)", "[x](javascript:alert(1))",
            "[x](smb://server/share)", "[x](x-apple.systempreferences:com.apple.preference)", "[x](relative/page)",
        ] {
            XCTAssertEqual(links(blocked), [], blocked)
            // The text stays, just not as a link.
            XCTAssertEqual(String(MarkdownInline.attributed(blocked).characters), "x", blocked)
        }
        XCTAssertEqual(links("[site](https://example.org/a)"), [URL(string: "https://example.org/a")!])
        XCTAssertEqual(links("[site](HTTP://example.org/)"), [URL(string: "HTTP://example.org/")!])
        XCTAssertEqual(links("[mail](mailto:someone@example.org)"), [URL(string: "mailto:someone@example.org")!])
        XCTAssertEqual(
            links("[a](https://a.example) and [b](file:///etc/passwd) and [c](https://c.example)"),
            [URL(string: "https://a.example")!, URL(string: "https://c.example")!])

        // Plain text and citation markers come out as before.
        XCTAssertEqual(String(MarkdownInline.attributed("Just **plain** text.").characters), "Just plain text.")
        let cited = MarkdownInline.attributed("Burns need cool water [1].")
        XCTAssertEqual(String(cited.characters), "Burns need cool water\u{2060}\u{202F}1\u{202F}.")
        XCTAssertEqual(cited.runs.compactMap { $0.link }, [])

        XCTAssertTrue(MarkdownInline.isAllowedLink(URL(string: "https://example.org")!))
        XCTAssertTrue(MarkdownInline.isAllowedLink(URL(string: "mailto:a@example.org")!))
        XCTAssertFalse(MarkdownInline.isAllowedLink(URL(string: "file:///tmp")!))
        XCTAssertFalse(MarkdownInline.isAllowedLink(URL(string: "zim://content/A/Page")!))
    }

    /// Answers may link places on the map in `MapLink`'s exact shape, and nothing else of the app's.
    func testAnswersKeepOnlyWebMailAndMapPlaceLinks() {
        let text = """
            [TGH](almanac://map?lat=43.6586&lon=-79.3882&name=Toronto%20General%20Hospital), \
            [Settings](almanac://settings), [Tiles](almanac://tiles/1/2/3), [Far](almanac://map?lat=95&lon=0&name=X), \
            [Exp](almanac://map?lat=1e1&lon=0), [Extra](almanac://map?lat=1&lon=2&zoom=4), [File](file:///etc/hosts), \
            [JS](javascript:alert(1)), [Zim](zim://content/A/Page), [Map page](almanac-map://app/page/map.html), \
            [Web](https://example.org), [Mail](mailto:a@example.org)
            """
        let links = MarkdownInline.attributed(text).runs.compactMap { $0.link?.absoluteString }
        XCTAssertEqual(
            links,
            [
                "almanac://map?lat=43.65860&lon=-79.38820&name=Toronto%20General%20Hospital", "https://example.org",
                "mailto:a@example.org",
            ])
        XCTAssertTrue(MarkdownInline.isAllowedAnswerLink(URL(string: "almanac://map?lat=1&lon=2&name=A")!))
        XCTAssertFalse(MarkdownInline.isAllowedAnswerLink(URL(string: "almanac://map?lat=1")!))
        XCTAssertFalse(MarkdownInline.isAllowedAnswerLink(URL(string: "almanac://settings")!))
        XCTAssertFalse(MarkdownInline.isAllowedLink(URL(string: "almanac://map?lat=1&lon=2")!), "never handed to the system")
    }

    func testMapRowsHaveAnIconAndCategoriesAColour() {
        let hospital = MapPlace(name: "H", kind: "hospital", lon: 0, lat: 0, rank: 0, group: .poi, category: "hospital")
        XCTAssertEqual(MapPlaceIcon.icon(for: hospital), .crossCase)
        XCTAssertEqual(MapPlaceIcon.tint(for: hospital), "medical")
        XCTAssertEqual(MapPlaceIcon.icon(for: MapPlace(name: "S", kind: "street", lon: 0, lat: 0, rank: 0, group: .street)), .road)
        XCTAssertEqual(MapPlaceIcon.icon(for: MapPlace(name: "L", kind: "lake", lon: 0, lat: 0, rank: 0, group: .water)), .waves)
        XCTAssertEqual(MapPlaceIcon.icon(for: MapPlace(name: "T", kind: "locality", lon: 0, lat: 0, rank: 0)), .buildings)
        XCTAssertEqual(MapPlaceIcon.icon(for: MapPlace(name: "M", kind: "museum", lon: 0, lat: 0, rank: 0, group: .poi)), .mappin)
        XCTAssertNil(MapPlaceIcon.tint(for: MapPlace(name: "M", kind: "museum", lon: 0, lat: 0, rank: 0, group: .poi)))
        XCTAssertEqual(Set(PlaceCategory.all.map(\.icon)).count, PlaceCategory.all.count, "each category looks different")
        for category in PlaceCategory.all {
            XCTAssertNotNil(MapTint.color(category.tint), category.id)
        }
        XCTAssertNil(MapTint.color(nil))
    }

    func testPlainTextSkipsHeadScriptsAndReferences() {
        let html = """
            <html><head><title>T</title><script>RLCONF = {"a":1}</script></head>
            <body><h1>Solar eclipse</h1><table class="infobox"><tr><td>x</td></tr></table>
            <p>A <b>solar eclipse</b> occurs when the Moon passes between Earth and the Sun.<sup class="reference">[1]</sup></p>
            <p>Second&nbsp;paragraph &amp; more &#8212; done.</p></body></html>
            """
        let text = LibraryService.plainText(fromHTML: html)
        XCTAssertEqual(
            text,
            "A solar eclipse occurs when the Moon passes between Earth and the Sun.\nSecond paragraph & more — done.")
    }

    func testStripsTrailingSourceList() {
        let answer = "Eclipses happen twice a year [1].\n\n### Sources\n[1] \"Solar eclipse\" - Wikipedia"
        XCTAssertEqual(CitationResolver.strippingSourceList(answer), "Eclipses happen twice a year [1].")
        XCTAssertEqual(CitationResolver.strippingSourceList("No list here."), "No list here.")
        XCTAssertEqual(
            CitationResolver.strippingSourceList("Hong Kong is bigger.\n\n*Sources: search \"Hong Kong\", read article 3*"),
            "Hong Kong is bigger.")
        let prose = "Vitamin C helps.\n\nSources of vitamin C include oranges."
        XCTAssertEqual(CitationResolver.strippingSourceList(prose), prose)
    }

    func testNonArticlesAreFiltered() {
        XCTAssertFalse(LibraryService.isArticle(title: "Category:Water by country", path: "Category:Water_by_country"))
        XCTAssertFalse(LibraryService.isArticle(title: "x", path: "A/File:Map.png"))
        XCTAssertTrue(LibraryService.isArticle(title: "Precipitation", path: "Precipitation"))
    }

    func testThreadTitleFromQuestion() {
        let title = ChatController.title(from: "How much bleach do I need to make water safe to drink?")
        XCTAssertFalse(title.isEmpty)
        XCTAssertLessThanOrEqual(title.count, 60)
    }
}
