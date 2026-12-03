import Foundation

/// The month a Library file was made, e.g. October 2026. Kiwix dates its files by month.
struct EditionMonth: Comparable, Hashable, Sendable {
    var year: Int
    var month: Int

    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "Oct 2026", the same whatever the Mac's language or region.
    var text: String { "\(Self.monthNames[month - 1]) \(year)" }

    /// Months since year 0, for comparing and counting.
    private var serial: Int { year * 12 + (month - 1) }

    static func < (a: Self, b: Self) -> Bool { a.serial < b.serial }

    /// Whole calendar months from `self` to `later` (Mar 2024 → Oct 2026 is 31).
    func months(until later: EditionMonth) -> Int { later.serial - serial }

    /// A ZIM `Date` ("2026-10-15", or just "2026-10"); nil for anything else.
    static func parse(metadataDate: String) -> EditionMonth? {
        let s = metadataDate.trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = s.dropFirst(7)
        guard rest.isEmpty || rest.first == "-" else { return nil }
        return yearMonth(s.prefix(7))
    }

    /// The date at the end of a Kiwix file name: `wikipedia_en_all_nopic_2026-10` (with or
    /// without `.zim`) → October 2026.
    static func parse(fileName: String) -> EditionMonth? {
        var name = fileName
        if name.lowercased().hasSuffix(".zim") { name = String(name.dropLast(4)) }
        guard name.count > 8, name.dropLast(7).last == "_" else { return nil }
        return yearMonth(name.suffix(7))
    }

    /// Exactly "YYYY-MM", with a plausible year and a real month.
    private static func yearMonth(_ s: Substring) -> EditionMonth? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard s.count == 7, parts.count == 2, parts[0].count == 4, parts[1].count == 2,
            parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
            let year = Int(parts[0]), let month = Int(parts[1]),
            (1990...2999).contains(year), (1...12).contains(month)
        else { return nil }
        return EditionMonth(year: year, month: month)
    }
}

extension EditionMonth {
    /// The month `date` falls in, in UTC like the Kiwix dates.
    init(date: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year ?? 2000, month: parts.month ?? 1)
    }
}

/// Where a cited article comes from, for its citation chip and the reader: the source's name
/// from the catalog ("Wikipedia", "Classic technology books") and the edition it was read
/// from ("Oct 2026").
///
/// Worked out from the citation's archive id, which is the Library file's name without `.zim`
/// (`wikipedia_en_all_nopic_2026-10`), so a saved conversation still names its sources after
/// the file is removed. Pure, so `LibraryService.citationSource(archiveID:)` only gathers the inputs.
struct CitationSource: Equatable, Sendable {
    var name: String
    var edition: EditionMonth?
    /// Books and source texts don't go out of date, so their editions never get the age hint.
    var timeless = false

    /// An edition this many months older than today is old enough to mention.
    static let oldAfterMonths = 18

    /// "Wikipedia · Oct 2026", or just the name when the edition isn't known.
    var label: String { [name, edition?.text].compactMap { $0 }.joined(separator: " · ") }

    /// Whether the edition is more than `oldAfterMonths` months before `now`. Never for timeless
    /// sources or an unknown edition.
    func isOld(now: Date = Date()) -> Bool {
        guard !timeless, let edition else { return false }
        return edition.months(until: EditionMonth(date: now)) > Self.oldAfterMonths
    }

    /// The quiet note shown when the edition is old: "Edition from Mar 2024"; nil otherwise.
    func ageHint(now: Date = Date()) -> String? {
        guard isOld(now: now), let edition else { return nil }
        return "Edition from \(edition.text)"
    }

    /// The name, then the edition or, when it's old, the hint: "Wikipedia · Oct 2026",
    /// "Wikipedia · Edition from Mar 2024".
    func detail(now: Date = Date()) -> String {
        [name, ageHint(now: now) ?? edition?.text].compactMap { $0 }.joined(separator: " · ")
    }

    /// For VoiceOver: "Source: Wikipedia, edition Oct 2026", or "Source: Wikipedia, older
    /// edition from Mar 2024" when it's old.
    func spokenLabel(now: Date = Date()) -> String {
        guard let edition else { return "Source: \(name)" }
        if isOld(now: now) { return "Source: \(name), older edition from \(edition.text)" }
        return "Source: \(name), edition \(edition.text)"
    }

    /// One of the user's own files: no edition to date it or call it old, just when it was
    /// added ("Your file, added Dec 3, 2026").
    static func myFile(addedAt: Date?, calendar: Calendar = .current) -> CitationSource {
        guard let addedAt else { return CitationSource(name: "Your file", edition: nil, timeless: true) }
        let parts = calendar.dateComponents([.year, .month, .day], from: addedAt)
        let month = EditionMonth.monthNames[min(max((parts.month ?? 1) - 1, 0), 11)]
        return CitationSource(name: "Your file, added \(month) \(parts.day ?? 1), \(parts.year ?? 2000)", edition: nil, timeless: true)
    }

    /// The source of articles from `archiveID`.
    /// - `catalog`: the catalog's Library items; a file is theirs when its name starts with one of
    ///   their editions' `filePrefix` (the longest wins).
    /// - `metadata`: the file's ZIM metadata ("Title", "Date") when it's open; nil when it isn't.
    ///
    /// The name is the catalog's: the item's own, a member's `label` in an item made of several, or
    /// "<item>: <file's title>" ("Practical Q&A: Cooking"). Files the catalog doesn't know (added by
    /// the user) use their own title. The edition is the metadata `Date`, else the file name's.
    static func resolve(archiveID: String, catalog: [CatalogLibraryItem], metadata: [String: String]?) -> CitationSource {
        func value(_ key: String) -> String? {
            let v = metadata?[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return v.isEmpty ? nil : v
        }
        let edition = value("Date").flatMap { EditionMonth.parse(metadataDate: $0) } ?? EditionMonth.parse(fileName: archiveID)
        let title = value("Title")

        if let match = owner(of: archiveID, in: catalog) {
            let (item, variant) = match
            var name = item.name
            if item.members != nil {
                if let own = variant.label?.trimmingCharacters(in: .whitespaces), !own.isEmpty {
                    name = own
                } else if let title = title.map(siteName), !title.isEmpty {
                    name = "\(item.name): \(title)"
                }
            }
            return CitationSource(name: name, edition: edition, timeless: item.timeless ?? false)
        }
        if archiveID.hasPrefix("wikipedia_") || title?.lowercased().hasPrefix("wikipedia") == true {
            return CitationSource(name: "Wikipedia", edition: edition)
        }
        return CitationSource(name: title ?? "Library", edition: edition)
    }

    /// The catalog item, and its edition or file, that a Library file belongs to.
    static func owner(of archiveID: String, in catalog: [CatalogLibraryItem]) -> (CatalogLibraryItem, CatalogZimVariant)? {
        var best: (CatalogLibraryItem, CatalogZimVariant)?
        for item in catalog where item.source == "kiwix" {
            for variant in item.editions where archiveID.hasPrefix(variant.filePrefix) {
                if variant.filePrefix.count > (best?.1.filePrefix.count ?? 0) { best = (item, variant) }
            }
        }
        return best
    }

    /// A Stack Exchange file's title without the network's name: "Cooking Stack Exchange" → "Cooking".
    private static func siteName(_ title: String) -> String {
        let suffix = " Stack Exchange"
        guard title.hasSuffix(suffix), title.count > suffix.count else { return title }
        return String(title.dropLast(suffix.count))
    }
}

extension LibraryService {
    private static let citationCatalog = CatalogStore.bundled().library
    private static var citationSources: [String: CitationSource] = [:]

    /// Where articles from `archiveID` come from. Read from the file's metadata while it's on this
    /// Mac (once per file); for a file that's gone, as in a saved conversation, from its name and
    /// the catalog.
    func citationSource(archiveID: String) -> CitationSource {
        if MyFilesIndex.owns(archiveID) { return .myFile(addedAt: nil) }
        if let cached = Self.citationSources[archiveID] { return cached }
        guard let archive = zim.archive(withID: archiveID) else {
            return CitationSource.resolve(archiveID: archiveID, catalog: Self.citationCatalog, metadata: nil)
        }
        var metadata: [String: String] = [:]
        metadata["Title"] = archive.metadataNamed("Title") ?? archive.title()
        metadata["Date"] = archive.metadataNamed("Date")
        let source = CitationSource.resolve(archiveID: archiveID, catalog: Self.citationCatalog, metadata: metadata)
        Self.citationSources[archiveID] = source
        return source
    }

    /// `citationSource(archiveID:)` for one citation: for one of the user's files, when it was added.
    func citationSource(archiveID: String, path: String) -> CitationSource {
        guard MyFilesIndex.owns(archiveID) else { return citationSource(archiveID: archiveID) }
        let file = MyFilePath(path).flatMap { MyFiles.shared.file(id: $0.fileID) }
        return .myFile(addedAt: file?.addedAt)
    }
}
