import Foundation

/// Part of a file's text: a page of a PDF (numbered from 1), or a whole document or chapter.
struct MyFileSection: Equatable, Sendable {
    var page: Int?
    var text: String
    /// Read from a picture of the page, because the page had no text of its own.
    var scanned = false
}

/// A passage of about `MyFileChunker.size` characters, as stored in the search index.
struct MyFileChunk: Equatable, Sendable {
    var page: Int?
    /// Position in the file, from 0, across pages.
    var ordinal: Int
    var text: String
    var scanned = false
}

/// The pure text work for My files: decoding, light Markdown cleanup, joining hard-wrapped
/// lines into paragraphs, and HTML to text without ever loading the HTML anywhere.
enum MyFileText {
    /// Text files: UTF-8 or UTF-16 with a byte-order mark, then UTF-8, then Latin-1, which
    /// reads any bytes.
    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? "" }
        if data.starts(with: [0xFE, 0xFF]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) ?? "" }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// At most `limit` characters, and whether anything was cut.
    static func capped(_ text: String, limit: Int) -> (text: String, cut: Bool) {
        guard text.utf8.count > limit, text.count > limit else { return (text, false) }
        return (String(text.prefix(limit)), true)
    }

    /// A web page's text, by the Library's own HTML-to-text code: never through WebKit or the
    /// system's HTML importer, which can fetch remote resources. Headings stay (the Library's
    /// version drops `h1`, an article's repeated title). Big pages are read in one pass.
    static func htmlText(_ html: String, limit: Int = MyFileExtractor.maxChars) -> String {
        let html = html.replacingOccurrences(of: "<h1", with: "<h2", options: .caseInsensitive)
            .replacingOccurrences(of: "</h1", with: "</h2", options: .caseInsensitive)
        if html.utf8.count > 1_000_000 { return LibraryService.bookText(fromHTML: html, maxChars: limit) }
        return LibraryService.plainText(fromHTML: html)
    }

    /// Markdown as plain text: headings, emphasis, links, images, code fences and quote marks
    /// go; the words stay. List items keep a bullet so they stay lines of their own.
    static func markdownText(_ markdown: String) -> String {
        var out: [String] = []
        var inFence = false
        for raw in normalizedLines(markdown) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                out.append("")
                continue
            }
            if inFence {
                out.append(raw)
                continue
            }
            if matches(trimmed, #"^\[[^\]]+\]:\s*\S+"#) { continue }
            if matches(trimmed, #"^([-*_]\s*){3,}$"#) || matches(trimmed, #"^=+$|^-+$"#) {
                out.append("")
                continue
            }
            if matches(trimmed, #"^#{1,6}\s"#) {
                let heading = replace(trimmed, #"^#{1,6}\s+|\s+#+\s*$"#, with: "")
                out.append(contentsOf: ["", inline(heading), ""])
                continue
            }
            var line = replace(raw, #"^\s*(>\s?)+"#, with: "")
            line = replace(line, #"^\s*(?:[-*+]|\d{1,3}[.)])\s+(?:\[[ xX]\]\s+)?"#, with: "• ")
            out.append(inline(line))
        }
        return out.joined(separator: "\n")
    }

    private static func inline(_ line: String) -> String {
        var s = line
        s = replace(s, #"!\[([^\]]*)\]\([^)]*\)"#, with: "$1")
        s = replace(s, #"\[([^\]]+)\]\([^)]*\)"#, with: "$1")
        s = replace(s, #"\[([^\]]+)\]\[[^\]]*\]"#, with: "$1")
        s = replace(s, #"<((?:https?|mailto):[^>\s]+)>"#, with: "$1")
        s = replace(s, #"</?[A-Za-z][^>]*>"#, with: "")
        s = replace(s, #"`([^`]+)`"#, with: "$1")
        s = replace(s, #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#, with: "$2")
        s = replace(s, #"(?<![\w*])\*(?=\S)(.+?)(?<=\S)\*(?![\w*])"#, with: "$1")
        s = replace(s, #"(?<![\w_])_(?=\S)(.+?)(?<=\S)_(?![\w_])"#, with: "$1")
        s = replace(s, #"~~(?=\S)(.+?)(?<=\S)~~"#, with: "$1")
        return s
    }

    /// Paragraphs from text whose lines were broken at the page width (PDFs, scans and many
    /// text files). Blank lines end a paragraph. Inside a block, a line carries on into the
    /// next when the next starts in lower case, or when it runs most of the block's width
    /// without ending a sentence. "exam-" then "ple" joins as "example".
    static func paragraphs(_ text: String) -> [String] {
        var out: [String] = []
        var block: [String] = []
        for line in normalizedLines(text) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                out.append(contentsOf: joined(block))
                block = []
            } else {
                block.append(trimmed)
            }
        }
        out.append(contentsOf: joined(block))
        return out
    }

    private static func joined(_ lines: [String]) -> [String] {
        let width = lines.map(\.count).max() ?? 0
        var out: [String] = []
        var current = ""
        for line in lines {
            if current.isEmpty {
                current = line
            } else if continues(current, with: line, width: width) {
                let hyphenated = current.hasSuffix("-") && current.dropLast().last?.isLetter == true && line.first?.isLowercase == true
                current = hyphenated ? String(current.dropLast()) + line : current + " " + line
            } else {
                out.append(current)
                current = line
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Whether `next` carries on the paragraph `line` is in (see `paragraphs`).
    static func continues(_ line: String, with next: String, width: Int) -> Bool {
        if next.hasPrefix("• ") { return false }
        if next.first?.isLowercase == true { return true }
        guard let last = line.last, width >= 40 else { return false }
        return !".!?:;。！？".contains(last) && line.count * 10 >= width * 6
    }

    private static func normalizedLines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    private static func replace(_ s: String, _ pattern: String, with template: String) -> String {
        s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
}

/// Cuts a file's sections into passages of about `size` characters on paragraph boundaries.
/// A passage never spans two pages, so every passage of a PDF has its page number.
enum MyFileChunker {
    static let size = 1500

    static func chunks(_ sections: [MyFileSection], size: Int = size) -> [MyFileChunk] {
        var out: [MyFileChunk] = []
        for section in sections {
            var current = ""
            for paragraph in MyFileText.paragraphs(section.text) {
                // A paragraph longer than a passage is cut after sentence ends.
                for piece in PassagePicker.chunks(paragraph, size: size / 2) where !piece.isEmpty {
                    if !current.isEmpty, current.count + piece.count + 1 > size {
                        out.append(MyFileChunk(page: section.page, ordinal: out.count, text: current, scanned: section.scanned))
                        current = ""
                    }
                    current += current.isEmpty ? piece : "\n" + piece
                }
            }
            if !current.isEmpty {
                out.append(MyFileChunk(page: section.page, ordinal: out.count, text: current, scanned: section.scanned))
            }
        }
        return out
    }
}
