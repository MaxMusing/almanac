import AppKit
import Foundation
import PDFKit

/// What reading a file gave: its text by page or section, and a note when it stopped early.
struct MyFileExtraction: Sendable {
    var sections: [MyFileSection]
    /// PDFs only: how many pages the file has.
    var pageCount: Int?
    /// "Almanac read the first 5,000 pages."
    var note: String?

    var scanned: Bool { sections.contains(\.scanned) }
}

/// Reads the text of a file in My files. Runs off the main thread, on Almanac's own copy.
/// Nothing here loads a file into a web view or the system's HTML importer, fetches anything
/// or runs anything; Word documents are checked like a zip first, so a crafted one can't
/// unpack gigabytes.
enum MyFileExtractor {
    static let maxPages = 5000
    static let maxChars = 20_000_000

    /// Reads a picture of a page that has no text of its own (see `MyFilePDF.recognizeText`).
    typealias Recognizer = @Sendable (CGImage) -> String?
    /// Pages read so far, and how many there are.
    typealias Progress = @Sendable (Int, Int) -> Void

    static func extract(
        _ url: URL, kind: MyFileKind, recognizer: Recognizer? = nil, progress: Progress? = nil
    ) throws -> MyFileExtraction {
        switch kind {
        case .pdf:
            return try MyFilePDF.extract(url, recognizer: recognizer, progress: progress)
        case .text, .markdown, .html:
            let raw = MyFileText.decode(try Data(contentsOf: url, options: .mappedIfSafe))
            let text = kind == .markdown ? MyFileText.markdownText(raw) : kind == .html ? MyFileText.htmlText(raw) : raw
            return single(text)
        case .rtf:
            return single(try attributedText(url, type: .rtf))
        case .docx:
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            // Only to apply the caps: the system reads the document itself.
            guard (try? ZipReader(data: data)) != nil else { throw MyFileRefusal.unreadable }
            return single(try attributedText(url, type: .officeOpenXML))
        case .epub:
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let book: (sections: [MyFileSection], cut: Bool)
            do {
                book = try EpubText.sections(data, limit: maxChars)
            } catch {
                throw MyFileRefusal.unreadable
            }
            return MyFileExtraction(sections: book.sections, note: book.cut ? charsNote : nil)
        }
    }

    static let charsNote = "Almanac read the first 20 million characters."

    private static func single(_ text: String) -> MyFileExtraction {
        let (kept, cut) = MyFileText.capped(text, limit: maxChars)
        let trimmed = kept.trimmingCharacters(in: .whitespacesAndNewlines)
        return MyFileExtraction(sections: trimmed.isEmpty ? [] : [MyFileSection(text: kept)], note: cut ? charsNote : nil)
    }

    /// RTF and Word documents through the system's readers, with the type given so it never
    /// guesses (and never falls back to the HTML importer). Attachments' placeholders go.
    private static func attributedText(_ url: URL, type: NSAttributedString.DocumentType) throws -> String {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: type]
        let text: NSAttributedString
        do {
            text = try NSAttributedString(url: url, options: options, documentAttributes: nil)
        } catch {
            throw MyFileRefusal.unreadable
        }
        return text.string.replacingOccurrences(of: "\u{FFFC}", with: "")
    }
}

/// PDFs: the text of each page, numbered from 1.
enum MyFilePDF {
    /// A page with fewer letters and digits than this has no real text of its own: a scan, or
    /// a picture with a page number.
    static let minPageText = 20

    /// Whether a page's own text is too little to count, so the page is read from a picture.
    static func isScanned(textLayer: String) -> Bool {
        var count = 0
        for scalar in textLayer.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            count += 1
            if count >= minPageText { return false }
        }
        return true
    }

    static func extract(_ url: URL, recognizer: MyFileExtractor.Recognizer?, progress: MyFileExtractor.Progress?) throws
        -> MyFileExtraction
    {
        guard let document = PDFDocument(url: url) else { throw MyFileRefusal.unreadable }
        if document.isLocked, !document.unlock(withPassword: "") { throw MyFileRefusal.locked }
        let total = document.pageCount
        let pages = min(total, MyFileExtractor.maxPages)
        var sections: [MyFileSection] = []
        var used = 0
        var note = total > pages ? "Almanac read the first \(pages.formatted()) of its \(total.formatted()) pages." : nil
        for index in 0..<pages {
            try Task.checkCancellation()
            let section: MyFileSection? = autoreleasepool {
                guard let page = document.page(at: index) else { return nil }
                let own = page.string ?? ""
                if isScanned(textLayer: own), let recognizer, let image = render(page, maxLongSide: ocrLongSide),
                    let read = recognizer(image), !isScanned(textLayer: read) || own.isEmpty
                {
                    return MyFileSection(page: index + 1, text: read, scanned: true)
                }
                return MyFileSection(page: index + 1, text: own)
            }
            progress?(index + 1, pages)
            guard var section else { continue }
            let (kept, cut) = MyFileText.capped(section.text, limit: MyFileExtractor.maxChars - used)
            section.text = kept
            used += kept.count
            if !kept.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sections.append(section) }
            if cut || used >= MyFileExtractor.maxChars {
                note = MyFileExtractor.charsNote
                break
            }
        }
        return MyFileExtraction(sections: sections, pageCount: total, note: note)
    }

    /// Pictures of pages for reading text from them are this many pixels on their long side.
    static let ocrLongSide = 2000

    /// A page drawn on white, `maxLongSide` pixels on its long side (never more than four
    /// times its size in points), turned the way it's shown.
    static func render(_ page: PDFPage, maxLongSide: Int) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        let turned = abs(page.rotation) % 180 == 90
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        let long = max(size.width, size.height)
        guard long > 0, maxLongSide > 0 else { return nil }
        let scale = min(CGFloat(maxLongSide) / long, 4)
        let width = max(1, min(maxLongSide, Int((size.width * scale).rounded(.down))))
        let height = max(1, min(maxLongSide, Int((size.height * scale).rounded(.down))))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }
}
