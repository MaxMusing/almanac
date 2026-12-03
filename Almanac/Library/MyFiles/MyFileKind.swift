import Foundation
import UniformTypeIdentifiers

/// The kinds of file My files reads. Everything else is turned away with one calm line.
enum MyFileKind: String, Codable, CaseIterable, Sendable {
    case pdf, text, markdown, rtf, docx, html, epub

    /// The file-name extensions Almanac accepts, and what each is read as. An `.rtfd` is a
    /// folder: its `TXT.rtf` is what gets copied.
    static let extensions: [String: MyFileKind] = [
        "pdf": .pdf, "txt": .text, "text": .text, "md": .markdown, "markdown": .markdown, "rtf": .rtf, "rtfd": .rtf,
        "docx": .docx, "html": .html, "htm": .html, "epub": .epub,
    ]

    /// For the open panel.
    static var contentTypes: [UTType] {
        extensions.keys.sorted().compactMap { UTType(filenameExtension: $0) }
    }

    /// The extension of Almanac's own copy, which is named `<id>.<extension>`.
    var storedExtension: String {
        switch self {
        case .pdf: "pdf"
        case .text: "txt"
        case .markdown: "md"
        case .rtf: "rtf"
        case .docx: "docx"
        case .html: "html"
        case .epub: "epub"
        }
    }

    /// How the Library names it: "PDF", "Word document".
    var displayName: String {
        switch self {
        case .pdf: "PDF"
        case .text: "Text"
        case .markdown: "Markdown"
        case .rtf: "Rich text"
        case .docx: "Word document"
        case .html: "Web page"
        case .epub: "EPUB book"
        }
    }

    /// What a file really is, from its extension and first bytes, or nil when Almanac can't
    /// read it. A file whose contents don't match its name (a `.pdf` that is really text) is
    /// read as text when it looks like text, and refused otherwise.
    static func detect(fileExtension: String, head: Data) -> MyFileKind? {
        guard let declared = extensions[fileExtension.lowercased()] else { return nil }
        switch declared {
        case .pdf where isPDF(head), .rtf where head.starts(with: Array("{\\rtf".utf8)):
            return declared
        case .docx where isZip(head), .epub where isZip(head):
            return declared
        case .text, .markdown, .html:
            return looksLikeText(head) ? declared : nil
        default:
            return looksLikeText(head) ? .text : nil
        }
    }

    /// PDFs start with `%PDF-`, though readers allow a little junk before it.
    static func isPDF(_ head: Data) -> Bool {
        head.prefix(1024).range(of: Data("%PDF-".utf8)) != nil
    }

    static func isZip(_ head: Data) -> Bool { head.starts(with: [0x50, 0x4B, 0x03, 0x04]) }

    /// Text has no NUL bytes, unless it's UTF-16 with a byte-order mark.
    static func looksLikeText(_ head: Data) -> Bool {
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return true }
        return !head.isEmpty && !head.contains(0)
    }
}

/// Why a file wasn't added, as one calm line.
enum MyFileRefusal: Error, Equatable, Sendable {
    case unsupported
    case folder
    case tooLarge
    case empty
    case unreadable
    case locked
    case noText

    func message(name: String) -> String {
        switch self {
        case .unsupported:
            "Almanac can’t read “\(name)”. It reads PDFs, Word documents, text, Markdown, RTF, web pages and EPUB books."
        case .folder: "“\(name)” is a folder. Add the files inside it instead."
        case .tooLarge: "“\(name)” is larger than 500 MB."
        case .empty: "“\(name)” is empty."
        case .unreadable: "Almanac couldn’t open “\(name)”."
        case .locked: "“\(name)” is protected with a password."
        case .noText: "Almanac found no text in “\(name)”."
        }
    }

    /// The note on the file's row when reading it failed.
    var rowNote: String {
        switch self {
        case .locked: "Protected with a password"
        case .noText: "No text Almanac can read"
        default: "Almanac couldn’t read this file"
        }
    }
}
