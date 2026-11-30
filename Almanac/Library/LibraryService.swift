import Foundation

struct LibrarySearchHit: Identifiable, Hashable, Sendable {
    var id: String { "\(archiveID)|\(path)" }
    var archiveID: String
    var title: String
    var path: String
    var snippet: String?
    var score: Float
}

@MainActor
final class LibraryService: ObservableObject {
    static let shared = LibraryService()

    @Published private(set) var openItems: [(id: String, title: String, path: URL)] = []
    @Published var isSearching = false

    let zim = AlmanacZimLibrary.shared()

    func refreshFromDisk() {
        let fm = FileManager.default
        let dir = AppPaths.library
        let zims =
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension.lowercased() == "zim" } ?? []
        for url in zims {
            let id = url.deletingPathExtension().lastPathComponent
            if openItems.contains(where: { $0.id == id }) { continue }
            do {
                try zim.openPath(url.path, archiveID: id)
                let title = zim.archive(withID: id)?.title() ?? id
                openItems.append((id, title, url))
            } catch {
                print(
                    "Failed to open ZIM \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    func open(url: URL, id: String? = nil) throws {
        let archiveID = id ?? url.deletingPathExtension().lastPathComponent
        try zim.openPath(url.path, archiveID: archiveID)
        let title = zim.archive(withID: archiveID)?.title() ?? archiveID
        if !openItems.contains(where: { $0.id == archiveID }) {
            openItems.append((archiveID, title, url))
        }
    }

    func close(id: String, deleteFile: Bool) {
        guard let item = openItems.first(where: { $0.id == id }) else { return }
        zim.closeArchiveID(id)
        openItems.removeAll { $0.id == id }
        if deleteFile { try? FileManager.default.removeItem(at: item.path) }
    }

    /// Open Library file for a Kiwix name, e.g. "wikipedia_en_100".
    func item(kiwixName: String, flavour: String = "") -> (id: String, title: String, path: URL)? {
        let prefix = flavour.isEmpty ? "\(kiwixName)_" : "\(kiwixName)_\(flavour)_"
        return openItems.first { $0.path.lastPathComponent.hasPrefix(prefix) }
    }

    func displayName(archiveID: String) -> String {
        let title = openItems.first { $0.id == archiveID }?.title ?? "Library"
        return title.lowercased().hasPrefix("wikipedia") ? "Wikipedia" : title
    }

    /// "November 2026 edition" from a Kiwix file name like `…_2026-11.zim`.
    func edition(archiveID: String) -> String {
        guard let item = openItems.first(where: { $0.id == archiveID }) else { return "" }
        let name = item.path.deletingPathExtension().lastPathComponent
        let size = (try? item.path.resourceValues(forKeys: [.fileSizeKey]).fileSize).map {
            Format.bytes(Int64($0))
        }
        var parts: [String] = []
        if name.hasPrefix("wikipedia_"), name.contains("_100_") { parts.append("Top 100 articles") }
        if let range = name.range(of: #"\d{4}-\d{2}$"#, options: .regularExpression) {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM"
            if let date = f.date(from: String(name[range])) {
                f.dateFormat = "MMMM yyyy"
                parts.append("\(f.string(from: date)) edition")
            }
        }
        if let size { parts.append(size) }
        return parts.joined(separator: " · ")
    }

    func mainPage(archiveID: String) -> String? {
        zim.archive(withID: archiveID)?.mainPagePath()
    }

    func search(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        isSearching = true
        defer { isSearching = false }
        let hits = zim.searchAll(query, limit: limit).filter { Self.isArticle(title: $0.title, path: $0.path) }
        return hits.prefix(limit).map {
            LibrarySearchHit(
                archiveID: openItems.first?.id ?? "lib",
                title: $0.title,
                path: $0.path,
                snippet: $0.snippet,
                score: $0.score
            )
        }
    }

    /// The open archives, for searching and reading off the main thread.
    var reader: LibraryReader { LibraryReader(zim: zim, archiveIDs: openItems.map(\.id)) }

    func searchAttributed(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        reader.search(query, limit: limit)
    }

    private nonisolated static let nonArticlePrefixes = [
        "Category:", "File:", "Template:", "Wikipedia:", "Help:", "Portal:", "Module:", "Draft:", "Special:",
    ]

    /// Search should only cite real articles, not category or file pages.
    nonisolated static func isArticle(title: String, path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return !nonArticlePrefixes.contains { title.hasPrefix($0) || name.hasPrefix($0) }
    }

    func readPlain(archiveID: String, path: String, maxChars: Int = 4000) -> String? {
        reader.readPlain(archiveID: archiveID, path: path, maxChars: maxChars)
    }

    /// Article body as readable text: no head, scripts, tables, or reference markers.
    nonisolated static func plainText(fromHTML html: String) -> String {
        var s = html
        if let body = s.range(of: "<body", options: .caseInsensitive) { s = String(s[body.lowerBound...]) }
        let drop = [
            #"<(script|style|noscript|table|figure|math)\b[\s\S]*?</\1>"#,
            #"<sup\b[^>]*class="[^"]*reference[^"]*"[\s\S]*?</sup>"#,
            #"<div\b[^>]*class="[^"]*(hatnote|navbox|reflist|thumb|shortdescription)[^"]*"[\s\S]*?</div>"#,
            #"<h1\b[\s\S]*?</h1>"#,
        ]
        for pattern in drop {
            s = s.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(
            of: #"</(p|h[2-6]|li|dd|dt|div|section)>|<br\s*/?>"#, with: "\n",
            options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: #"\[\d+\]|\[citation needed\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[ \t\x{00A0}]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*\n\s*"#, with: "\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        for (k, v) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        let re = try? NSRegularExpression(pattern: #"&#(x?)([0-9a-fA-F]+);"#)
        let ns = out as NSString
        var result = ""
        var last = 0
        for m in re?.matches(in: out, range: NSRange(location: 0, length: ns.length)) ?? [] {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let hex = ns.substring(with: m.range(at: 1)) == "x"
            let num = ns.substring(with: m.range(at: 2))
            if let code = UInt32(num, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
            }
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    func readHTML(archiveID: String, path: String) -> (title: String, html: Data, mime: String)? {
        reader.readHTML(archiveID: archiveID, path: path)
    }

    func toolSpecs() -> [EngineToolSpec] {
        [
            EngineToolSpec(
                name: "search",
                description:
                    "Keyword search across the offline Library (Wikipedia and other ZIM files).",
                parametersJSONSchema: [
                    "type": "object",
                    "properties": [
                        "queries": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "2-3 keyword queries",
                        ]
                    ],
                    "required": ["queries"],
                ]
            ),
            EngineToolSpec(
                name: "read",
                description: "Read a Library article by path and return plain text.",
                parametersJSONSchema: [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string"],
                        "archive_id": ["type": "string"],
                    ],
                    "required": ["path"],
                ]
            ),
        ]
    }
}

/// libzim archives are safe to read from any thread, and the bridge locks its archive table.
extension AlmanacZimLibrary: @unchecked Sendable {}

/// Searches and reads a fixed set of open archives. Safe to use off the main thread, so
/// tool calls don't stall the UI while an answer starts.
struct LibraryReader: Sendable {
    let zim: AlmanacZimLibrary
    let archiveIDs: [String]

    func search(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var results: [LibrarySearchHit] = []
        for id in archiveIDs {
            guard let archive = zim.archive(withID: id) else { continue }
            for h in archive.search(query, limit: limit) where LibraryService.isArticle(title: h.title, path: h.path) {
                results.append(
                    LibrarySearchHit(archiveID: id, title: h.title, path: h.path, snippet: h.snippet, score: h.score))
            }
        }
        return Array(results.sorted { $0.score > $1.score }.prefix(limit))
    }

    func readHTML(archiveID: String, path: String) -> (title: String, html: Data, mime: String)? {
        guard let content = zim.archive(withID: archiveID)?.content(atPath: path) else { return nil }
        return (content.title, content.data, content.mimeType)
    }

    func readPlain(archiveID: String, path: String, maxChars: Int = 4000) -> String? {
        guard let content = readHTML(archiveID: archiveID, path: path) else { return nil }
        let text = LibraryService.plainText(fromHTML: String(decoding: content.html, as: UTF8.self))
        return String(text.prefix(maxChars))
    }
}
