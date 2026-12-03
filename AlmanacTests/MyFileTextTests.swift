import AppKit
import PDFKit
import XCTest

@testable import Almanac

/// Reading the text of the user's own files: every format from files made in the test, the
/// caps, and files that aren't what their name says.
final class MyFileTextTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try MyFilesFixtures.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func file(_ name: String, _ contents: Data) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }

    private func text(of extraction: MyFileExtraction) -> String {
        extraction.sections.map(\.text).joined(separator: "\n")
    }

    // MARK: Kinds

    func testKindsFromExtensionAndContents() {
        let pdf = Data("%PDF-1.7\n".utf8)
        let zip = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00])
        let plain = Data("Just some notes.\n".utf8)
        XCTAssertEqual(MyFileKind.detect(fileExtension: "PDF", head: pdf), .pdf)
        XCTAssertEqual(MyFileKind.detect(fileExtension: "pdf", head: plain), .text, "a .pdf that is really text")
        XCTAssertNil(MyFileKind.detect(fileExtension: "pdf", head: Data([0x00, 0x01, 0x02, 0x00])))
        XCTAssertEqual(MyFileKind.detect(fileExtension: "docx", head: zip), .docx)
        XCTAssertEqual(MyFileKind.detect(fileExtension: "epub", head: zip), .epub)
        XCTAssertNil(MyFileKind.detect(fileExtension: "docx", head: zip.prefix(2) + Data([0, 0])))
        XCTAssertEqual(MyFileKind.detect(fileExtension: "rtf", head: Data("{\\rtf1\\ansi".utf8)), .rtf)
        XCTAssertEqual(MyFileKind.detect(fileExtension: "md", head: plain), .markdown)
        XCTAssertEqual(MyFileKind.detect(fileExtension: "htm", head: Data("<p>Hi</p>".utf8)), .html)
        XCTAssertEqual(MyFileKind.detect(fileExtension: "txt", head: Data([0xFF, 0xFE, 0x41, 0x00])), .text)
        XCTAssertNil(MyFileKind.detect(fileExtension: "mov", head: plain))
        XCTAssertNil(MyFileKind.detect(fileExtension: "txt", head: Data()))
        XCTAssertNil(MyFileKind.detect(fileExtension: "doc", head: plain), "old Word files aren't read")
    }

    func testEveryKindHasAnExtensionAndAContentType() {
        for kind in MyFileKind.allCases {
            XCTAssertEqual(MyFileKind.extensions[kind.storedExtension], kind)
            XCTAssertFalse(kind.displayName.isEmpty)
        }
        XCTAssertFalse(MyFileKind.contentTypes.isEmpty)
    }

    // MARK: Text files

    func testTextEncodings() {
        XCTAssertEqual(MyFileText.decode(Data("café".utf8)), "café")
        XCTAssertEqual(MyFileText.decode(Data([0xEF, 0xBB, 0xBF]) + Data("café".utf8)), "café")
        XCTAssertEqual(MyFileText.decode(Data([0xFF, 0xFE]) + "café".data(using: .utf16LittleEndian)!), "café")
        XCTAssertEqual(MyFileText.decode(Data([0xFE, 0xFF]) + "café".data(using: .utf16BigEndian)!), "café")
        XCTAssertEqual(MyFileText.decode(Data([0x63, 0x61, 0x66, 0xE9])), "café", "Latin-1 when it isn't UTF-8")
        XCTAssertEqual(MyFileText.decode(Data()), "")
    }

    func testMarkdownLosesItsMarkup() {
        let markdown = """
            # Garden plan

            Plant **tomatoes** after the _last frost_, see [the almanac](https://example.com/a).
            ![a photo](photo.jpg)

            - water `daily`
            - [x] mulch beds

            > Quoted advice.

            ```
            code stays
            ```
            [ref]: https://example.com
            """
        let text = MyFileText.markdownText(markdown)
        XCTAssertTrue(text.contains("Garden plan"))
        XCTAssertFalse(text.contains("#"))
        XCTAssertTrue(text.contains("Plant tomatoes after the last frost, see the almanac."), text)
        XCTAssertFalse(text.contains("https://"))
        XCTAssertTrue(text.contains("a photo"))
        XCTAssertTrue(text.contains("• water daily"))
        XCTAssertTrue(text.contains("• mulch beds"))
        XCTAssertTrue(text.contains("Quoted advice."))
        XCTAssertFalse(text.contains(">"))
        XCTAssertTrue(text.contains("code stays"))
        XCTAssertFalse(text.contains("```"))
    }

    func testHardWrappedLinesBecomeParagraphs() {
        let text = """
            The lease runs for twelve months from the first day of the month in which the
            tenant moves in, and renews by itself unless either side gives written no-
            tice sixty days before it ends.

            Pets
            • Cats are allowed.
            • Dogs need the landlord's written consent.
            """
        let paragraphs = MyFileText.paragraphs(text)
        XCTAssertEqual(paragraphs.count, 4, "\(paragraphs)")
        XCTAssertTrue(paragraphs[0].hasPrefix("The lease runs"))
        XCTAssertTrue(paragraphs[0].contains("written notice sixty days"), paragraphs[0])
        XCTAssertEqual(paragraphs[1], "Pets")
        XCTAssertEqual(paragraphs[2], "• Cats are allowed.")
        // Short lines aren't joined just because the block is short.
        XCTAssertEqual(MyFileText.paragraphs("Name: Ada\nPhone: 555 0100"), ["Name: Ada", "Phone: 555 0100"])
    }

    func testChunksKeepPagesAndParagraphs() {
        let paragraph = String(repeating: "Water the beans every morning before it gets hot. ", count: 12)
        let sections = [
            MyFileSection(page: 1, text: [paragraph, paragraph, paragraph].joined(separator: "\n\n")),
            MyFileSection(page: 2, text: "Short page two text that still counts as a passage."),
            MyFileSection(page: 3, text: "   "),
        ]
        let chunks = MyFileChunker.chunks(sections)
        XCTAssertEqual(chunks.map(\.ordinal), Array(chunks.indices))
        XCTAssertEqual(chunks.last?.page, 2)
        XCTAssertTrue(chunks.allSatisfy { $0.page != nil })
        XCTAssertTrue(chunks.filter { $0.page == 1 }.count >= 2, "three long paragraphs don't fit one passage")
        for chunk in chunks { XCTAssertLessThanOrEqual(chunk.text.count, MyFileChunker.size * 2, chunk.text) }
        // One long paragraph with no breaks is cut after sentences.
        let long = String(repeating: "A sentence about soil and compost goes here. ", count: 200)
        let pieces = MyFileChunker.chunks([MyFileSection(text: long)])
        XCTAssertGreaterThan(pieces.count, 3)
        XCTAssertTrue(pieces.allSatisfy { $0.page == nil && $0.text.count <= MyFileChunker.size * 2 })
        XCTAssertTrue(pieces.dropLast().allSatisfy { $0.text.hasSuffix(".") })
    }

    func testCapsStopCleanly() {
        let (kept, cut) = MyFileText.capped(String(repeating: "a", count: 100), limit: 40)
        XCTAssertEqual(kept.count, 40)
        XCTAssertTrue(cut)
        XCTAssertFalse(MyFileText.capped("short", limit: 40).cut)
    }

    func testPlainAndMarkdownFiles() throws {
        let txt = try file("notes.txt", Data("Buy seeds.\nCall the plumber about the leak.".utf8))
        XCTAssertTrue(text(of: try MyFileExtractor.extract(txt, kind: .text)).contains("plumber"))
        let md = try file("plan.md", Data("## Trip\n\nPack the **tent**.".utf8))
        let read = text(of: try MyFileExtractor.extract(md, kind: .markdown))
        XCTAssertTrue(read.contains("Pack the tent."), read)
        XCTAssertFalse(read.contains("**"))
    }

    func testEmptyFilesGiveNoSections() throws {
        let empty = try file("empty.txt", Data())
        XCTAssertTrue(try MyFileExtractor.extract(empty, kind: .text).sections.isEmpty)
        let blank = try file("blank.md", Data("   \n\n".utf8))
        XCTAssertTrue(try MyFileExtractor.extract(blank, kind: .markdown).sections.isEmpty)
    }

    // MARK: HTML

    func testHTMLKeepsTheWordsAndNothingThatRuns() throws {
        let html = """
            <html><head><title>Ignore</title><script src="https://tracker.example/t.js"></script>
            <style>body { background: url(https://tracker.example/bg.png) }</style></head>
            <body><h1>Recipe card</h1>
            <script>document.write('stolen'); fetch('https://tracker.example/x')</script>
            <p>Soak the beans overnight.</p><img src="https://tracker.example/pixel.gif" alt="">
            <iframe src="https://tracker.example/frame"></iframe>
            <p>Simmer for an hour &amp; salt at the end.</p></body></html>
            """
        let url = try file("recipe.html", Data(html.utf8))
        let read = text(of: try MyFileExtractor.extract(url, kind: .html))
        XCTAssertTrue(read.contains("Recipe card"), "headings stay")
        XCTAssertTrue(read.contains("Soak the beans overnight."))
        XCTAssertTrue(read.contains("Simmer for an hour & salt at the end."))
        XCTAssertFalse(read.contains("stolen"))
        XCTAssertFalse(read.contains("tracker.example"))
        XCTAssertFalse(read.contains("background"))
    }

    // MARK: RTF and Word

    func testRTF() throws {
        let url = dir.appendingPathComponent("letter.rtf")
        try MyFilesFixtures.writeAttributed("Dear neighbour,\nThe fence repair is booked for Tuesday.", type: .rtf, to: url)
        let read = text(of: try MyFileExtractor.extract(url, kind: .rtf))
        XCTAssertTrue(read.contains("fence repair is booked for Tuesday"), read)
        XCTAssertFalse(read.contains("\\rtf"))
    }

    func testWordDocument() throws {
        let url = dir.appendingPathComponent("minutes.docx")
        try MyFilesFixtures.writeAttributed("Meeting minutes\nThe budget for the roof is 4,200 dollars.", type: .officeOpenXML, to: url)
        let read = text(of: try MyFileExtractor.extract(url, kind: .docx))
        XCTAssertTrue(read.contains("budget for the roof is 4,200 dollars"), read)
    }

    func testDamagedFilesAreRefusedNotCrashed() throws {
        let docx = try file("broken.docx", Data([0x50, 0x4B, 0x03, 0x04]) + Data(repeating: 7, count: 200))
        XCTAssertThrowsError(try MyFileExtractor.extract(docx, kind: .docx))
        let pdf = try file("fake.pdf", Data("This is not a PDF at all.".utf8))
        XCTAssertThrowsError(try MyFileExtractor.extract(pdf, kind: .pdf)) { error in
            XCTAssertEqual(error as? MyFileRefusal, .unreadable)
        }
        let epub = try file("broken.epub", Data([0x50, 0x4B, 0x03, 0x04, 1, 2, 3]))
        XCTAssertThrowsError(try MyFileExtractor.extract(epub, kind: .epub))
        let rtf = try file("broken.rtf", Data([0x7B, 0x5C, 0x72, 0x74, 0x66, 0x00, 0xFF]))
        XCTAssertNoThrow(try? MyFileExtractor.extract(rtf, kind: .rtf))
    }

    // MARK: PDF

    func testPDFPagesKeepTheirNumbers() throws {
        let url = dir.appendingPathComponent("manual.pdf")
        MyFilesFixtures.writePDF(
            pages: [
                "Chapter one. Unpack the heater and set it on a flat floor away from curtains.",
                "Chapter two. Clean the filter every month with warm soapy water and let it dry.",
            ], to: url)
        let extraction = try MyFileExtractor.extract(url, kind: .pdf)
        XCTAssertEqual(extraction.pageCount, 2)
        XCTAssertEqual(extraction.sections.map(\.page), [1, 2])
        XCTAssertTrue(extraction.sections[1].text.contains("Clean the filter"), extraction.sections[1].text)
        XCTAssertFalse(extraction.scanned)
        let chunks = MyFileChunker.chunks(extraction.sections)
        XCTAssertEqual(chunks.map(\.page), [1, 2])
    }

    func testPDFProgressCountsPages() throws {
        let url = dir.appendingPathComponent("three.pdf")
        MyFilesFixtures.writePDF(pages: ["One page of text here, long enough.", "Two", "Three pages of text here."], to: url)
        let seen = Counter()
        _ = try MyFileExtractor.extract(url, kind: .pdf, progress: { done, total in seen.add(done, total) })
        XCTAssertEqual(seen.values.map(\.0), [1, 2, 3])
        XCTAssertEqual(Set(seen.values.map(\.1)), [3])
    }

    // MARK: EPUB

    func testEpubChaptersInSpineOrder() throws {
        for deflate in [false, true] {
            let data = MyFilesFixtures.epub(
                chapters: [
                    ("text/one.xhtml", "<html><body><h1>Chapter 1</h1><p>The ship left the harbour at dawn.</p></body></html>"),
                    ("text/two%20b.xhtml", "<html><body><p>By noon the wind had turned.</p><script>alert(1)</script></body></html>"),
                ], deflate: deflate)
            let url = try file("book-\(deflate).epub", data)
            let extraction = try MyFileExtractor.extract(url, kind: .epub)
            XCTAssertEqual(extraction.sections.count, 2, "deflate \(deflate)")
            XCTAssertTrue(extraction.sections[0].text.contains("Chapter 1"))
            XCTAssertTrue(extraction.sections[0].text.contains("harbour at dawn"))
            XCTAssertTrue(extraction.sections[1].text.contains("wind had turned"))
            XCTAssertFalse(text(of: extraction).contains("alert"))
        }
    }

    func testEpubPathsStayInsideTheBook() {
        XCTAssertEqual(EpubText.resolve("text/one.xhtml#part2", from: "OEBPS"), "OEBPS/text/one.xhtml")
        XCTAssertEqual(EpubText.resolve("../Text/a%20b.xhtml", from: "OEBPS/sub"), "OEBPS/Text/a b.xhtml")
        XCTAssertNil(EpubText.resolve("../../etc/passwd", from: "OEBPS"))
        XCTAssertNil(EpubText.resolve("https://example.com/remote.xhtml", from: "OEBPS"))
        XCTAssertNil(EpubText.resolve("/abs.xhtml", from: ""))
        XCTAssertFalse(ZipReader.isSafe("../evil"))
        XCTAssertFalse(ZipReader.isSafe("a/../../evil"))
        XCTAssertFalse(ZipReader.isSafe("/etc/passwd"))
        XCTAssertFalse(ZipReader.isSafe("a\\b"))
        XCTAssertTrue(ZipReader.isSafe("OEBPS/text/one.xhtml"))
    }

    func testEpubChapterOutsideTheBookIsSkipped() throws {
        let data = MyFilesFixtures.epub(chapters: [
            ("../../outside.xhtml", "<p>never read</p>"), ("in.xhtml", "<p>The only chapter that is read.</p>"),
        ])
        let extraction = try MyFileExtractor.extract(try file("escape.epub", data), kind: .epub)
        XCTAssertEqual(extraction.sections.map(\.text), ["The only chapter that is read."])
    }

    func testZipBombsAreRefused() throws {
        // Declares a huge entry: refused before anything is unpacked.
        var zip = MyFilesFixtures.zip([("big.xhtml", Data(repeating: 0x41, count: 10))])
        let central = try XCTUnwrap(zip.range(of: Data([0x50, 0x4B, 0x01, 0x02])))
        zip.replaceSubrange((central.lowerBound + 24)..<(central.lowerBound + 28), with: Data([0, 0, 0, 0x50]))
        XCTAssertThrowsError(try ZipReader(data: zip)) { XCTAssertEqual($0 as? ZipReader.Failure, .tooLarge) }

        // Unpacks far more than its packed size.
        let zeros = Data(repeating: 0, count: 8 << 20)
        let ratio = try ZipReader(data: MyFilesFixtures.zip([("zeros", zeros)], deflate: true))
        XCTAssertThrowsError(try ratio.read("zeros")) { XCTAssertEqual($0 as? ZipReader.Failure, .tooLarge) }

        // Too many entries.
        var many = MyFilesFixtures.zip([("a", Data("x".utf8))])
        let end = many.count - 22
        many.replaceSubrange((end + 10)..<(end + 12), with: Data([0x11, 0x27]))
        XCTAssertThrowsError(try ZipReader(data: many)) { XCTAssertEqual($0 as? ZipReader.Failure, .tooManyEntries) }

        XCTAssertThrowsError(try ZipReader(data: Data("not a zip".utf8))) { XCTAssertEqual($0 as? ZipReader.Failure, .notZip) }
        let small = try ZipReader(data: MyFilesFixtures.zip([("ok.txt", Data("fine".utf8))], deflate: true))
        XCTAssertEqual(String(decoding: try small.read("ok.txt"), as: UTF8.self), "fine")
        XCTAssertThrowsError(try small.read("../ok.txt")) { XCTAssertEqual($0 as? ZipReader.Failure, .unsafeName) }
    }
}

/// Calls seen from a progress closure.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(Int, Int)] = []

    func add(_ a: Int, _ b: Int) { lock.withLock { items.append((a, b)) } }
    var values: [(Int, Int)] { lock.withLock { items } }
}
