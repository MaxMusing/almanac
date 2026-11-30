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

    func searchAttributed(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var results: [LibrarySearchHit] = []
        for item in openItems {
            guard let archive = zim.archive(withID: item.id) else { continue }
            let hits = archive.search(query, limit: limit)
            for h in hits where Self.isArticle(title: h.title, path: h.path) {
                results.append(
                    LibrarySearchHit(
                        archiveID: item.id, title: h.title, path: h.path, snippet: h.snippet,
                        score: h.score))
            }
        }
        return Array(results.sorted { $0.score > $1.score }.prefix(limit))
    }

    private static let nonArticlePrefixes = [
        "Category:", "File:", "Template:", "Wikipedia:", "Help:", "Portal:", "Module:", "Draft:", "Special:",
    ]

    /// Search should only cite real articles, not category or file pages.
    static func isArticle(title: String, path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return !nonArticlePrefixes.contains { title.hasPrefix($0) || name.hasPrefix($0) }
    }

    func readPlain(archiveID: String, path: String, maxChars: Int = 4000) -> String? {
        zim.archive(withID: archiveID)?.plainText(atPath: path, maxChars: maxChars)
    }

    func readHTML(archiveID: String, path: String) -> (title: String, html: Data, mime: String)? {
        guard let content = zim.archive(withID: archiveID)?.content(atPath: path) else {
            return nil
        }
        return (content.title, content.data, content.mimeType)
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
