import AppKit
import Compression
import CoreText
import Foundation
import XCTest

@testable import Almanac

/// Files for the My files tests, made in the test: PDFs drawn with Core Text (pages of text,
/// or a picture only), RTF and Word documents written by the system, and zips for EPUB books.
enum MyFilesFixtures {
    static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-myfiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }

    /// A US Letter PDF with one page per string; nil draws a page that is only a picture.
    static func writePDF(pages: [String?], to url: URL) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        for text in pages {
            context.beginPDFPage(nil)
            if let text {
                let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)])
                let setter = CTFramesetterCreateWithAttributedString(attributed)
                let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: box.insetBy(dx: 72, dy: 72), transform: nil), nil)
                CTFrameDraw(frame, context)
            } else if let image = picture() {
                context.draw(image, in: CGRect(x: 72, y: 200, width: 468, height: 400))
            }
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// Grey bars on white: ink, but no text layer.
    static func picture() -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        context.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        for row in 0..<8 { context.fill(CGRect(x: 20, y: 20 + row * 32, width: 300 - row * 20, height: 12)) }
        return context.makeImage()
    }

    static func writeAttributed(_ text: String, type: NSAttributedString.DocumentType, to url: URL) throws {
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let data = try attributed.data(
            from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: type])
        try data.write(to: url)
    }

    /// A zip of `entries` (name, contents), each stored or deflated. CRCs are left at 0: the
    /// reader doesn't check them.
    static func zip(_ entries: [(name: String, data: Data)], deflate: Bool = false) -> Data {
        var out = Data()
        var central = Data()
        for (name, data) in entries {
            let packed = deflate ? deflated(data) : data
            let method: UInt16 = deflate ? 8 : 0
            let offset = UInt32(out.count)
            let nameBytes = Data(name.utf8)
            out.append(le32(0x0403_4B50))
            out.append(le16(20) + le16(0) + le16(method) + le16(0) + le16(0))
            out.append(le32(0) + le32(UInt32(packed.count)) + le32(UInt32(data.count)))
            out.append(le16(UInt16(nameBytes.count)) + le16(0))
            out.append(nameBytes)
            out.append(packed)
            central.append(le32(0x0201_4B50))
            central.append(le16(20) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0))
            central.append(le32(0) + le32(UInt32(packed.count)) + le32(UInt32(data.count)))
            central.append(le16(UInt16(nameBytes.count)) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0))
            central.append(le32(offset))
            central.append(nameBytes)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x0605_4B50) + le16(0) + le16(0))
        out.append(le16(UInt16(entries.count)) + le16(UInt16(entries.count)))
        out.append(le32(UInt32(central.count)) + le32(centralOffset) + le16(0))
        return out
    }

    /// Raw DEFLATE, as zips store it.
    static func deflated(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        var out = Data(count: data.count + 1024)
        let size = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!, dst.count, src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        return out.prefix(size)
    }

    /// An EPUB whose spine lists `chapters` in order; hrefs may be percent-encoded.
    static func epub(chapters: [(file: String, html: String)], manifestExtra: String = "", deflate: Bool = false) -> Data {
        let container = """
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """
        let items = chapters.enumerated().map { i, c in
            "<item id=\"c\(i)\" href=\"\(c.file)\" media-type=\"application/xhtml+xml\"/>"
        }
        let spine = chapters.indices.map { "<itemref idref=\"c\($0)\"/>" }
        let opf = """
            <?xml version="1.0"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
              <manifest>\(items.joined())\(manifestExtra)</manifest>
              <spine>\(spine.joined())</spine>
            </package>
            """
        var entries: [(name: String, data: Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)), ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
        ]
        for c in chapters where !c.file.hasPrefix("..") {
            entries.append(("OEBPS/" + (c.file.removingPercentEncoding ?? c.file), Data(c.html.utf8)))
        }
        return zip(entries, deflate: deflate)
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
}
