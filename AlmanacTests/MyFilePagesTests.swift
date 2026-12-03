import ImageIO
import PDFKit
import XCTest

@testable import Almanac

/// Scanned PDFs: telling a page that is only a picture from one with text, reading it from a
/// picture of the page, and the cached page images the vision model will be given.
final class MyFilePagesTests: XCTestCase {
    private var dir: URL!
    private let text = "Warranty card. Keep this card with your receipt. The heater is covered for two years from purchase."

    override func setUpWithError() throws {
        dir = try MyFilesFixtures.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func pdf(_ pages: [String?]) -> URL {
        let url = dir.appendingPathComponent("\(UUID().uuidString).pdf")
        MyFilesFixtures.writePDF(pages: pages, to: url)
        return url
    }

    func testScannedPageDetection() throws {
        XCTAssertTrue(MyFilePDF.isScanned(textLayer: ""))
        XCTAssertTrue(MyFilePDF.isScanned(textLayer: "  12 \n"))
        XCTAssertTrue(MyFilePDF.isScanned(textLayer: "- 3 -  Fig. 2"))
        XCTAssertFalse(MyFilePDF.isScanned(textLayer: text))

        let document = try XCTUnwrap(PDFDocument(url: pdf([text, nil])))
        XCTAssertFalse(MyFilePDF.isScanned(textLayer: document.page(at: 0)?.string ?? ""))
        XCTAssertTrue(MyFilePDF.isScanned(textLayer: document.page(at: 1)?.string ?? ""), "a page that is only a picture")
    }

    func testScannedPagesAreReadFromAPicture() throws {
        let url = pdf([text, nil])
        let sizes = Counter()
        let extraction = try MyFileExtractor.extract(
            url, kind: .pdf,
            recognizer: { image in
                sizes.add(image.width, image.height)
                return "Receipt from the hardware store, paid in full on the fourth of May."
            })
        XCTAssertEqual(extraction.sections.map(\.page), [1, 2])
        XCTAssertEqual(extraction.sections.map(\.scanned), [false, true])
        XCTAssertTrue(extraction.scanned)
        XCTAssertTrue(extraction.sections[1].text.contains("hardware store"))
        XCTAssertEqual(sizes.values.count, 1, "only the page without text is read from a picture")
        XCTAssertEqual(sizes.values.map { max($0.0, $0.1) }, [MyFilePDF.ocrLongSide])
        let chunks = MyFileChunker.chunks(extraction.sections)
        XCTAssertEqual(chunks.map(\.scanned), [false, true])

        // Without a reader for pictures, the page keeps what little it has and isn't marked.
        let plain = try MyFileExtractor.extract(url, kind: .pdf)
        XCTAssertFalse(plain.scanned)
        XCTAssertEqual(plain.sections.map(\.page), [1])
    }

    func testRenderingIsCappedOnTheLongSide() throws {
        let document = try XCTUnwrap(PDFDocument(url: pdf([text])))
        let page = try XCTUnwrap(document.page(at: 0))
        for side in [200, 1000, 2000] {
            let image = try XCTUnwrap(MyFilePDF.render(page, maxLongSide: side))
            XCTAssertEqual(max(image.width, image.height), side)
            XCTAssertEqual(Double(image.width) / Double(image.height), 612.0 / 792.0, accuracy: 0.01)
        }
        // Turned pages swap their sides.
        page.rotation = 90
        let turned = try XCTUnwrap(MyFilePDF.render(page, maxLongSide: 1000))
        XCTAssertGreaterThan(turned.width, turned.height)
        // Never blown up past four times the page's size in points.
        let tiny = try XCTUnwrap(MyFilePDF.render(page, maxLongSide: 100_000))
        XCTAssertEqual(max(tiny.width, tiny.height), 792 * 4)
    }

    func testPageImagesAreCachedJPEGsWithinTheCap() throws {
        let id = UUID().uuidString
        let file = pdf([text, nil])
        let cache = dir.appendingPathComponent("pages", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

        let url = try MyFilePages.image(pdf: file, fileID: id, page: 2, maxLongSide: 1200, cache: cache)
        XCTAssertEqual(url.lastPathComponent, "\(id)-p2-1200.jpg")
        XCTAssertEqual(url.deletingLastPathComponent().path, cache.path)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int)
        let height = try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int)
        XCTAssertEqual(max(width, height), 1200)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        // The same request is the same file, drawn once.
        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        let again = try MyFilePages.image(pdf: file, fileID: id, page: 2, maxLongSide: 1200, cache: cache)
        XCTAssertEqual(again, url)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, modified)

        XCTAssertThrowsError(try MyFilePages.image(pdf: file, fileID: id, page: 3, maxLongSide: 1200, cache: cache)) {
            XCTAssertEqual($0 as? MyFilePages.Failure, .badPage)
        }
        XCTAssertThrowsError(try MyFilePages.image(pdf: file, fileID: "../x", page: 1, maxLongSide: 1200, cache: cache)) {
            XCTAssertEqual($0 as? MyFilePages.Failure, .notFound)
        }
        let huge = try MyFilePages.image(pdf: file, fileID: id, page: 1, maxLongSide: 50_000, cache: cache)
        XCTAssertEqual(huge.lastPathComponent, "\(id)-p1-4096.jpg", "sizes are capped")

        MyFilePages.removeCached(fileID: id, in: cache)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.path), [])
    }
}
