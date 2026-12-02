import Foundation

extension LibraryService {
    /// Pages with more text than this are whole books (Project Gutenberg keeps each book on one
    /// page, 250 KB to 6 MB): passages are picked from all of their text, not just the start.
    nonisolated static let longPageChars = 80_000
    /// How much of a book is read. Far more than any book in the Library, so this only guards
    /// against a broken page.
    nonisolated static let maxBookChars = 12_000_000

    /// A page's text to pick passages from: `plainText(fromHTML:)` for an article, or for a page
    /// with more than `longPageChars` characters, all of it as `bookText(fromHTML:)`.
    nonisolated static func passageText(fromHTML html: String) -> String {
        let text = plainText(fromHTML: html)
        guard text.utf8.count > longPageChars, text.count > longPageChars else { return text }
        return bookText(fromHTML: html)
    }

    /// The text of a whole book, read in one pass over the HTML so a 6 MB page takes a moment.
    /// It keeps what `plainText(fromHTML:)` keeps, a line for each paragraph, heading, list item
    /// or line break. Line breaks in the HTML inside a paragraph are spaces, as on screen (Project
    /// Gutenberg wraps its HTML at about 70 columns); page numbers in the margin ("( 34 )") and
    /// footnote marks ("[22]") go. At most about `maxChars` characters (bytes of UTF-8).
    nonisolated static func bookText(fromHTML html: String, maxChars: Int = LibraryService.maxBookChars) -> String {
        var scanner = BookTextScanner(html: Array(html.utf8), limit: maxChars)
        return scanner.run()
    }
}

/// `LibraryService.bookText(fromHTML:)`: HTML bytes in, text bytes out, each byte looked at a
/// bounded number of times.
private struct BookTextScanner {
    let html: [UInt8]
    let limit: Int
    var out: [UInt8] = []
    /// A space or a line break is due before the next character written.
    var space = false
    var newline = false
    /// Inside `<pre>`, where line breaks are kept.
    var preformatted = 0

    /// Left out with everything inside, as `plainText(fromHTML:)` does (and `h1`, the title,
    /// which the reader shows already).
    static let dropped: Set<String> = [
        "head", "title", "script", "style", "noscript", "template", "table", "figure", "math", "svg", "h1",
    ]
    /// Elements whose content is raw text that may hold "<": the end tag is all that ends them.
    static let rawText: Set<String> = ["script", "style"]
    /// Elements that start a new line.
    static let blocks: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "br", "caption", "center", "dd", "details", "div", "dl",
        "dt", "figcaption", "footer", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre",
        "section", "summary", "tr", "ul",
    ]

    init(html: [UInt8], limit: Int) {
        self.html = html
        self.limit = limit
        out.reserveCapacity(min(html.count, limit))
    }

    mutating func run() -> String {
        var i = find(Array("<body".utf8), from: 0, caseInsensitive: true) ?? 0
        // A character cut in two at the limit would be garbled, so its remaining bytes still go in.
        while i < html.count, out.count < limit || html[i] & 0xC0 == 0x80 {
            let byte = html[i]
            switch byte {
            case UInt8(ascii: "<"):
                i = tag(at: i)
            case UInt8(ascii: "&"):
                i = entity(at: i)
            case UInt8(ascii: "["):
                i = bracket(at: i)
            case 0x0A where preformatted > 0:
                newline = true
                i += 1
            case 0x20, 0x09, 0x0A, 0x0D, 0x0C:
                space = true
                i += 1
            case 0xC2 where i + 1 < html.count && html[i + 1] == 0xA0:
                // A no-break space.
                space = true
                i += 2
            default:
                write([byte])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Writes `bytes`, after the space or line break due before them (none at the very start).
    mutating func write(_ bytes: [UInt8]) {
        if !out.isEmpty {
            if newline {
                out.append(0x0A)
            } else if space {
                out.append(0x20)
            }
        }
        newline = false
        space = false
        out.append(contentsOf: bytes)
    }

    /// Reads the tag at `i` (or a comment, or a stray "<") and returns where the text goes on.
    mutating func tag(at i: Int) -> Int {
        if starts(with: Array("<!--".utf8), at: i) {
            return find(Array("-->".utf8), from: i + 4).map { $0 + 3 } ?? html.count
        }
        var j = i + 1
        let closing = j < html.count && html[j] == UInt8(ascii: "/")
        if closing { j += 1 }
        let nameStart = j
        while j < html.count, Self.isNameByte(html[j]) { j += 1 }
        guard j > nameStart else {
            // "<!DOCTYPE …>" or "<?xml …?>"; anything else is a "<" in the text.
            if j < html.count, html[j] == UInt8(ascii: "!") || html[j] == UInt8(ascii: "?") {
                return (find([UInt8(ascii: ">")], from: j) ?? html.count) + 1
            }
            write([UInt8(ascii: "<")])
            return i + 1
        }
        let name = Self.lowercased(html[nameStart..<j])
        guard let end = find([UInt8(ascii: ">")], from: j) else { return html.count }
        if closing {
            if Self.blocks.contains(name) { newline = true }
            if name == "pre" { preformatted = max(0, preformatted - 1) }
            return end + 1
        }
        let selfClosing = html[end - 1] == UInt8(ascii: "/")
        if Self.dropped.contains(name) || dropsByAttributes(name, attributes: j..<end) {
            space = true
            return selfClosing ? end + 1 : skip(Array(name.utf8), from: end + 1)
        }
        if Self.blocks.contains(name) { newline = true }
        if name == "pre", !selfClosing { preformatted += 1 }
        return end + 1
    }

    /// Wikipedia's notes, navigation boxes, image frames and reference marks, which
    /// `plainText(fromHTML:)` drops too, Project Gutenberg's page numbers, and the Project
    /// Gutenberg header and licence around a book.
    private func dropsByAttributes(_ name: String, attributes: Range<Int>) -> Bool {
        guard ["div", "sup", "span", "section"].contains(name) else { return false }
        let text = Self.lowercased(html[attributes])
        guard text.contains("class=") || text.contains("id=") else { return false }
        if text.contains("\"pg-header\"") || text.contains("\"pg-footer\"") { return true }
        switch name {
        case "div":
            return ["hatnote", "navbox", "reflist", "thumb", "shortdescription"].contains { text.contains($0) }
        case "sup":
            return text.contains("reference")
        case "span":
            return text.contains("pagenum")
        default:
            return false
        }
    }

    /// Where the text goes on after the element `name` that starts at `start` ends, counting
    /// elements of the same name nested inside it.
    private func skip(_ name: [UInt8], from start: Int) -> Int {
        let raw = Self.rawText.contains(String(decoding: name, as: UTF8.self))
        var depth = 1
        var k = start
        while let lt = find([UInt8(ascii: "<")], from: k) {
            k = lt + 1
            if starts(with: [UInt8(ascii: "/")] + name, at: lt + 1, caseInsensitive: true), !isNameByte(at: lt + 2 + name.count) {
                depth -= 1
                if depth == 0 { return (find([UInt8(ascii: ">")], from: lt) ?? html.count) + 1 }
            } else if !raw, starts(with: name, at: lt + 1, caseInsensitive: true), !isNameByte(at: lt + 1 + name.count) {
                let end = find([UInt8(ascii: ">")], from: lt) ?? html.count
                if end < html.count, html[end - 1] != UInt8(ascii: "/") { depth += 1 }
            }
        }
        return html.count
    }

    /// Decodes the entity at `i` ("&amp;", "&#233;", "&#x2014;"). An unknown one stays as written,
    /// as in `plainText(fromHTML:)`.
    mutating func entity(at i: Int) -> Int {
        var j = i + 1
        while j < html.count, j - i <= 10, Self.isNameByte(html[j]) || html[j] == UInt8(ascii: "#") { j += 1 }
        guard j < html.count, html[j] == UInt8(ascii: ";"), j > i + 1 else {
            write([UInt8(ascii: "&")])
            return i + 1
        }
        guard let scalar = Self.decode(String(decoding: html[(i + 1)..<j], as: UTF8.self)) else {
            write([UInt8(ascii: "&")])
            return i + 1
        }
        if scalar == " " || scalar == "\u{00A0}" {
            space = true
        } else {
            write(Array(String(Character(scalar)).utf8))
        }
        return j + 1
    }

    private static let named: [String: Unicode.Scalar] = [
        "nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
    ]

    private static func decode(_ name: String) -> Unicode.Scalar? {
        if let scalar = named[name] { return scalar }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap { Unicode.Scalar($0) }
    }

    /// Footnote marks ("[22]") and "[citation needed]" go, as in `plainText(fromHTML:)`.
    mutating func bracket(at i: Int) -> Int {
        var j = i + 1
        while j < html.count, html[j] >= UInt8(ascii: "0"), html[j] <= UInt8(ascii: "9") { j += 1 }
        if j > i + 1, j < html.count, html[j] == UInt8(ascii: "]") { return j + 1 }
        let needed = Array("[citation needed]".utf8)
        if starts(with: needed, at: i) { return i + needed.count }
        write([UInt8(ascii: "[")])
        return i + 1
    }

    // MARK: Bytes

    private static func isNameByte(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39) || b == UInt8(ascii: "-")
    }

    private func isNameByte(at i: Int) -> Bool { i < html.count && Self.isNameByte(html[i]) }

    private static func lower(_ b: UInt8) -> UInt8 { b >= 0x41 && b <= 0x5A ? b | 0x20 : b }

    private static func lowercased(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.map(lower), as: UTF8.self)
    }

    private func starts(with pattern: [UInt8], at i: Int, caseInsensitive: Bool = false) -> Bool {
        guard i >= 0, i + pattern.count <= html.count else { return false }
        for (k, p) in pattern.enumerated() {
            let b = html[i + k]
            if caseInsensitive ? Self.lower(b) != Self.lower(p) : b != p { return false }
        }
        return true
    }

    /// The first place at or after `from` where `pattern` starts.
    private func find(_ pattern: [UInt8], from: Int, caseInsensitive: Bool = false) -> Int? {
        guard let first = pattern.first, from < html.count else { return nil }
        var i = from
        while i + pattern.count <= html.count {
            let b = html[i]
            if b == first || (caseInsensitive && Self.lower(b) == Self.lower(first)),
                starts(with: pattern, at: i, caseInsensitive: caseInsensitive)
            {
                return i
            }
            i += 1
        }
        return nil
    }
}
