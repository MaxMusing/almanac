import Foundation

/// The quiet credit line at the end of every Library article, e.g.
/// "From Wikipedia, the free encyclopedia · CC BY-SA 4.0 · November 2026 edition".
///
/// Built from the Library item's own metadata (Title, Creator, License, Date), so collections
/// added from Settings get a sensible line too.
struct ArticleAttribution: Equatable, Sendable {
    var source: String
    var license: String?
    var licenseURL: URL?
    var edition: String?

    var text: String { [source, license, edition].compactMap { $0 }.joined(separator: " · ") }

    /// Wikimedia projects publish their text under CC BY-SA 4.0.
    private static let wikimediaProjects = [
        "wikipedia", "wikivoyage", "wiktionary", "wikibooks", "wikiquote", "wikisource", "wikinews", "wikiversity",
        "wikispecies",
    ]

    /// Collections whose files don't say enough, by their Creator (lowercased), each checked by
    /// hand against the source's own license page. Their license wins over the file's, which is
    /// missing or terse ("CC-BY-SA" with no version).
    private struct Known: Sendable {
        /// The start of the line, when the file's title doesn't name the source well.
        var source: String? = nil
        /// Named after the title: a Stack Exchange site is known by its topic ("Homebrewing Q&A").
        var network: String? = nil
        var license: String
        /// Where the license is explained, when it isn't a Creative Commons license with a version.
        var licenseURL: String? = nil
    }

    private static let known: [String: Known] = [
        "ifixit": Known(license: "CC BY-NC-SA 3.0"),
        "appropedia": Known(license: "CC BY-SA 4.0"),
        "energypedia": Known(license: "CC BY-SA 3.0"),
        "wikiciv": Known(license: "CC BY-SA 4.0"),
        // By date of contribution: CC BY-SA 2.5, 3.0 or 4.0.
        "stack exchange": Known(network: "Stack Exchange", license: "CC BY-SA", licenseURL: "https://stackoverflow.com/help/licensing"),
        // Project Gutenberg's own words; it no longer says "public domain".
        "gutenberg.org": Known(
            source: "From Project Gutenberg", license: "Not protected by copyright in the US",
            licenseURL: "https://www.gutenberg.org/policy/license.html"),
        // Public domain works, or free licenses (each work's page says which); contributors' text is CC BY-SA 4.0.
        "wikisource": Known(
            license: "Public domain and free licenses", licenseURL: "https://en.wikisource.org/wiki/Wikisource:Copyright_policy"),
    ]

    /// `metadata` holds the item's metadata by name ("Title", "Creator", "License", "Date");
    /// `fallbackName` is what the app calls the item when its metadata says nothing useful.
    static func make(metadata: [String: String], fallbackName: String) -> ArticleAttribution {
        func value(_ key: String) -> String? {
            let v = metadata[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return v.isEmpty ? nil : v
        }
        let title = value("Title") ?? fallbackName
        let creator = value("Creator")
        let project = creator.flatMap { c in wikimediaProjects.first { $0 == c.lowercased() } }
        let entry = creator.flatMap { Self.known[$0.lowercased()] }

        // Collections cut from a Wikimedia project (WikiMed, Top 100) credit the project; the
        // collection's own name is already in the page header.
        let source: String
        if let fixed = entry?.source {
            source = fixed
        } else if project == "wikipedia" {
            source = "From Wikipedia, the free encyclopedia"
        } else if let creator, project != nil {
            source = "From \(creator)"
        } else if let creator, title.lowercased().hasPrefix(creator.lowercased()) {
            // "iFixit in English" by iFixit reads better as just "iFixit", spelled as in the
            // title ("WikiCiv" by "Wikiciv").
            source = "From \(title.prefix(creator.count))"
        } else {
            source = "From \(title)" + (entry?.network.map { " on \($0)" } ?? "")
        }

        // Metadata licenses are free text; anything long would crowd the line.
        var license = entry?.license ?? value("License").flatMap { $0.count <= 40 ? $0 : nil }
        if license == nil, project != nil { license = "CC BY-SA 4.0" }

        return ArticleAttribution(
            source: source, license: license,
            licenseURL: entry?.licenseURL.flatMap { URL(string: $0) } ?? license.flatMap(creativeCommonsURL),
            edition: value("Date").flatMap { edition(fromDate: $0) })
    }

    /// "CC BY-SA 4.0" → https://creativecommons.org/licenses/by-sa/4.0/
    static func creativeCommonsURL(_ license: String) -> URL? {
        let parts = license.uppercased().replacingOccurrences(of: "-", with: " ").split(separator: " ")
        guard parts.count >= 3, parts.first == "CC", let version = parts.last, Double(version) != nil else { return nil }
        let terms = parts.dropFirst().dropLast().map { $0.lowercased() }
        guard terms.first == "by", terms.allSatisfy({ ["by", "sa", "nc", "nd"].contains($0) }) else { return nil }
        return URL(string: "https://creativecommons.org/licenses/\(terms.joined(separator: "-"))/\(version)/")
    }

    /// ZIM dates are "2026-11-01" → "November 2026 edition".
    static func edition(fromDate date: String) -> String? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        guard let parsed = parser.date(from: String(date.prefix(10))) else { return nil }
        parser.dateFormat = "MMMM yyyy"
        return parser.string(from: parsed) + " edition"
    }

    /// The line as a JavaScript object literal for `almanacAttribution(…)` in the article page.
    var script: String {
        var object: [String: String] = ["source": source]
        if let license { object["license"] = license }
        if let licenseURL { object["licenseURL"] = licenseURL.absoluteString }
        if let edition { object["edition"] = edition }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
            let json = String(data: data, encoding: .utf8)
        else { return "null" }
        return "window.almanacAttribution && almanacAttribution(\(json));"
    }
}

extension LibraryService {
    private static var attributions: [String: ArticleAttribution] = [:]

    /// The credit line for articles from `archiveID`. Read once per Library item.
    func attribution(archiveID: String) -> ArticleAttribution {
        if let cached = Self.attributions[archiveID] { return cached }
        let archive = zim.archive(withID: archiveID)
        var metadata: [String: String] = [:]
        for key in ["Title", "Creator", "License", "Date"] {
            if let value = archive?.metadataNamed(key) { metadata[key] = value }
        }
        let fallback = openItems.first { $0.id == archiveID }?.title ?? "your Library"
        let attribution = ArticleAttribution.make(metadata: metadata, fallbackName: fallback)
        Self.attributions[archiveID] = attribution
        return attribution
    }
}
