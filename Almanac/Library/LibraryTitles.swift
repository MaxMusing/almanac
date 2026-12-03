import Foundation

/// The name the app shows for a Library file, everywhere it names one (Settings, the Library
/// browser, search results, the model's sources): the catalog's name when the file belongs to a
/// catalog item, else the title in the file. Files' own titles can repeat: both of Project
/// Gutenberg's subject collections call themselves "Project Gutenberg Library".
///
/// - A Wikipedia, in any language or edition: "Wikipedia".
/// - A file of an item made of several: its `label` in the catalog, else its own title (the
///   Stack Exchange sites name themselves well), else the item's name.
/// - A one-file item, or an earlier edition of one: the item's name ("iFixit repair guides").
/// - A file the catalog doesn't know (added by the user): its own title.
struct LibraryTitles: Sendable {
    private struct Entry: Sendable {
        /// `CatalogZimVariant.filePrefix`.
        var prefix: String
        /// Nil: the file's own title, with `fallback` when it has none.
        var title: String?
        var fallback: String
    }

    /// Longest prefix first, so `wikipedia_en_all_maxi_` wins over a shorter one it starts with.
    private let entries: [Entry]

    static let bundled = LibraryTitles(catalog: CatalogStore.bundled())

    init(catalog: Catalog) {
        var entries: [Entry] = []
        for item in catalog.library where item.source == "kiwix" {
            if item.isWikipedia {
                entries += item.editions.map { Entry(prefix: $0.filePrefix, title: "Wikipedia", fallback: "Wikipedia") }
            } else if let members = item.members {
                entries += members.map { Entry(prefix: $0.filePrefix, title: $0.label, fallback: item.name) }
            } else {
                entries += item.editions.map { Entry(prefix: $0.filePrefix, title: item.name, fallback: item.name) }
            }
        }
        self.entries = entries.sorted { $0.prefix.count > $1.prefix.count }
    }

    /// - Parameters:
    ///   - fileName: e.g. `gutenberg_en_lcc-t_2026-01.zim`.
    ///   - fileTitle: the `Title` in the file's metadata.
    func title(fileName: String, fileTitle: String) -> String {
        let own = fileTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let entry = entries.first(where: { fileName.hasPrefix($0.prefix) }) {
            return entry.title ?? (own.isEmpty ? entry.fallback : own)
        }
        if LibraryService.isWikipedia(title: own, file: URL(fileURLWithPath: fileName)) { return "Wikipedia" }
        return own.isEmpty ? fileName : own
    }
}
