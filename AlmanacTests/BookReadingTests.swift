import XCTest

@testable import Almanac

/// Reading a whole book: Project Gutenberg keeps each book on one HTML page of up to 6 MB, and
/// `read` has to find a passage anywhere in it, not only in the first 80,000 characters.
final class BookReadingTests: XCTestCase {
    private let chisel =
        "To temper a cold chisel, heat the cutting end to a cherry red and quench it in brine until a straw colour shows."

    /// A Project Gutenberg style page with `count` paragraphs: HTML wrapped at about 70 columns
    /// inside each paragraph, page numbers in the margin and footnote marks, and `special` as the
    /// paragraph at `depth` (0…1) of the book.
    private func book(paragraphs count: Int, special: String, at depth: Double) -> String {
        var html = """
            <!DOCTYPE html><html lang="en"><head><title>A Book of Farm Work</title>
            <style>p { margin-top: 0.75em; }</style></head><body>
            <p>The Project Gutenberg eBook, A Book of Farm Work, by Anonymous</p>
            <h1>A BOOK OF FARM WORK</h1>

            """
        let at = Int(Double(count) * depth)
        for i in 0..<count {
            if i == at {
                html += "<p>\(special)</p>\n"
                continue
            }
            if i % 20 == 0 { html += "<h2>CHAPTER \(i / 20 + 1).</h2>\n" }
            html += """
                <p>Paragraph \(i) tells of the long road north, of fences and barns and of the slow
                winter evenings by the fire,<a href="#Footnote_\(i)"><sup>[\(i % 50 + 1)]</sup></a> when the old farmer counted
                <span class="pagenum"><a href="" id="Page_\(i)"></a>( \(i) )</span>
                his sheep and mended his nets by lamplight.</p>

                """
        }
        return html + "</body></html>"
    }

    /// The same book with no paragraph breaks at all: one block of sentences.
    private func unbrokenBook(sentences count: Int, special: String, at depth: Double) -> String {
        let at = Int(Double(count) * depth)
        let sentences = (0..<count).map { i in
            i == at ? special : "Sentence \(i) tells of fences and barns and of the farmer who counted his sheep at dusk."
        }
        return "<html><body><div>" + sentences.joined(separator: " ") + "</div></body></html>"
    }

    func testReadFindsAPassageDeepInALongBook() {
        let html = book(paragraphs: 17_000, special: chisel, at: 0.7)
        XCTAssertGreaterThan(html.utf8.count, 3_000_000)
        let started = Date()
        let passage = LibraryReadTool.passage(fromHTML: html, queries: ["temper cold chisel"], title: "A Book of Farm Work")
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertTrue(passage.contains(chisel), passage)
        // The opening is still there, and the passage stays within the read budget.
        XCTAssertTrue(passage.hasPrefix("The Project Gutenberg eBook, A Book of Farm Work"), passage)
        XCTAssertLessThanOrEqual(passage.count, 2200)
        // Well under a second in a release build; this is a Debug test build, so the bound is loose.
        XCTAssertLessThan(elapsed, 10, "reading a 3 MB page took \(elapsed) s")
    }

    func testReadFindsAPassageInABookWithoutParagraphBreaks() {
        let html = unbrokenBook(sentences: 30_000, special: chisel, at: 0.7)
        XCTAssertGreaterThan(html.utf8.count, 2_000_000)
        let passage = LibraryReadTool.passage(fromHTML: html, queries: ["temper cold chisel"], title: "Farm work")
        XCTAssertTrue(passage.contains(chisel), passage)
    }

    func testReadFindsAPassageAmongManyShortParagraphs() {
        let paragraphs = (0..<60_000).map { "<p>Line \($0) is about the farm and the barn and the sheep.</p>" }
        let at = 42_000
        let html =
            "<html><body>" + paragraphs[..<at].joined(separator: "\n") + "<p>\(chisel)</p>"
            + paragraphs[at...].joined(separator: "\n") + "</body></html>"
        let passage = LibraryReadTool.passage(fromHTML: html, queries: ["temper cold chisel"], title: "Farm work")
        XCTAssertTrue(passage.contains(chisel), passage)
    }

    /// Pages up to 80,000 characters (every article) are read exactly as before.
    func testShortPagesReadAsBefore() {
        let article = """
            <html><head><title>Burn</title></head><body><h1>Burn</h1>
            <p>A <b>burn</b> is an injury to skin, or other tissues, caused by heat, electricity, chemicals, friction, or radiation.<sup class="reference">[1]</sup></p>
            <p>Burns are generally preventable. Treatment depends on the severity of the burn. Superficial burns may be managed with little more than simple pain medication, while major burns may require prolonged treatment in specialized burn centers. Cooling with tap water may help pain and decrease damage; however, prolonged cooling may result in low body temperature.</p>
            <ul><li>First-degree burns are red without blisters and last about three days.</li></ul>
            </body></html>
            """
        let long = book(paragraphs: 300, special: chisel, at: 0.7)
        let queries = ["first aid for burn", "how to treat burns at home", "temper cold chisel", "Burn"]
        for html in [article, long] {
            let text = LibraryService.plainText(fromHTML: html)
            XCTAssertLessThanOrEqual(text.count, LibraryService.longPageChars)
            XCTAssertEqual(LibraryService.passageText(fromHTML: html), text)
            let before = PassagePicker.pick(
                String(text.prefix(80_000)), queries: Array(queries.suffix(3)) + ["Burn"], budget: 2000, leadBudget: 400,
                window: 700)
            XCTAssertEqual(LibraryReadTool.passage(fromHTML: html, queries: queries, title: "Burn"), before)
        }
    }

    func testLongPagesAreReadInFull() {
        let html = book(paragraphs: 2_000, special: chisel, at: 0.9)
        XCTAssertGreaterThan(LibraryService.plainText(fromHTML: html).count, LibraryService.longPageChars)
        let text = LibraryService.passageText(fromHTML: html)
        XCTAssertTrue(text.contains(chisel))
        // Wrapped lines are joined into their paragraph; page numbers and footnote marks go.
        let paragraph =
            "Paragraph 7 tells of the long road north, of fences and barns and of the slow winter evenings by the fire, when the old farmer counted his sheep and mended his nets by lamplight."
        XCTAssertTrue(text.contains(paragraph), String(text.prefix(1000)))
        XCTAssertFalse(text.contains("( 7 )"))
    }

    func testBookTextKeepsParagraphsAndJoinsWrappedLines() {
        let html = """
            <html><head><title>T</title><style>p { color: red }</style></head><body>
            <h1>THE BOOK</h1>
            <p>The first line wraps
            here, and goes on.<a href="#n1"><sup>[22]</sup></a> Then
            <span class="pagenum"><a id="Page_34"></a>( 34 )</span>
            it ends &amp; stops.</p>
            <p>Second&nbsp;paragraph.<br/>After a break.</p>
            <pre>one
            two</pre>
            <script>var a = "<p>no</p>";</script>
            </body></html>
            """
        XCTAssertEqual(
            LibraryService.bookText(fromHTML: html),
            "The first line wraps here, and goes on. Then it ends & stops.\nSecond paragraph.\nAfter a break.\none\ntwo")
    }

    func testBookTextDropsWhatPlainTextDrops() {
        let html = """
            <html><head><title>T</title><script>RLCONF = {"a":1}</script></head>
            <body><h1>Solar eclipse</h1><table class="infobox"><tr><td>x</td></tr></table>
            <div class="hatnote">For other uses, see <a>Eclipse</a>.</div>
            <p>A <b>solar eclipse</b> occurs when the Moon passes between Earth and the Sun.<sup class="reference">[1]</sup></p>
            <p>Second&nbsp;paragraph &amp; more &#8212; done.</p></body></html>
            """
        let expected = "A solar eclipse occurs when the Moon passes between Earth and the Sun.\nSecond paragraph & more — done."
        XCTAssertEqual(LibraryService.bookText(fromHTML: html), expected)
        XCTAssertEqual(LibraryService.plainText(fromHTML: html), expected)
    }

    func testBookTextStopsAtTheLimitWithoutBreakingACharacter() {
        let html = "<p>" + String(repeating: "é", count: 100) + "</p>"
        XCTAssertEqual(LibraryService.bookText(fromHTML: html, maxChars: 51), String(repeating: "é", count: 26))
    }

    func testLongParagraphsAreCutAtSentenceEnds() {
        let sentence = "The farmer mended the fence by the barn before the rain came in. "
        let paragraph = String(repeating: sentence, count: 200).trimmingCharacters(in: .whitespaces)
        let pieces = PassagePicker.chunks(paragraph)
        XCTAssertGreaterThan(pieces.count, 4)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 4500 && $0.hasSuffix(".") }, "\(pieces.map(\.count))")
        XCTAssertEqual(pieces.joined(separator: " "), paragraph)
        XCTAssertEqual(PassagePicker.chunks("Short."), ["Short."])
    }
}
