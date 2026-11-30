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

    func testSearchQueryDropsStopWords() {
        XCTAssertEqual(
            ChatController.searchQuery(from: "What causes a solar eclipse, and how often do they happen?"),
            "causes solar eclipse happen")
    }

    func testStripsTrailingSourceList() {
        let answer = "Eclipses happen twice a year [1].\n\n### Sources\n[1] \"Solar eclipse\" - Wikipedia"
        XCTAssertEqual(ChatController.strippingSourceList(answer), "Eclipses happen twice a year [1].")
        XCTAssertEqual(ChatController.strippingSourceList("No list here."), "No list here.")
    }

    func testCitationsReferencedKeepsOnlyCited() {
        let cites = (1...3).map {
            Citation(id: "\($0)", index: $0, title: "T\($0)", path: "p\($0)", archiveID: "a", snippet: nil)
        }
        let used = ChatController.citationsReferenced(in: "One [1] and three [3].", from: cites)
        XCTAssertEqual(used.map(\.index), [1, 3])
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
