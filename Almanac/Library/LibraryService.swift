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

    private let zim = AlmanacZimLibrary.shared()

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

    func search(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        isSearching = true
        defer { isSearching = false }
        let hits = zim.searchAll(query, limit: limit)
        return hits.map {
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
        isSearching = true
        defer { isSearching = false }
        var results: [LibrarySearchHit] = []
        for item in openItems {
            guard let archive = zim.archive(withID: item.id) else { continue }
            let hits = archive.search(query, limit: limit)
            for h in hits {
                results.append(
                    LibrarySearchHit(
                        archiveID: item.id, title: h.title, path: h.path, snippet: h.snippet,
                        score: h.score))
            }
        }
        return Array(results.sorted { $0.score > $1.score }.prefix(limit))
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
