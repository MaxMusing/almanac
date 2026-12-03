import Foundation

/// An article in an open archive.
struct ArticleRef: Hashable, Codable, Sendable {
    var archiveID: String
    var path: String
    var title: String
}

/// What the Library home shows for one archive.
struct LibraryArchiveInfo: Identifiable, Sendable {
    var id: String
    var name: String
    var edition: String
    var summary: String?
    var articleCount: Int
    var illustration: Data?
    var mainPath: String?
}

struct FeaturedArticle: Sendable {
    var ref: ArticleRef
    var excerpt: String
    var image: Data?
}

extension LibraryReader {
    /// Title matches across archives, best archive first. Fast enough to run on every keystroke.
    func suggest(_ query: String, limit: Int = 8) -> [LibrarySearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var out: [LibrarySearchHit] = []
        var seen = Set<String>()
        for id in archiveIDs {
            guard let archive = zim.archive(withID: id) else { continue }
            for h in archive.suggest(q, limit: limit) where LibraryService.isArticle(title: h.title, path: h.path) {
                let hit = LibrarySearchHit(archiveID: id, title: h.title, path: h.path, snippet: nil, score: h.score)
                if seen.insert(hit.id).inserted { out.append(hit) }
            }
        }
        for hit in myFiles?.suggest(q, limit: limit) ?? [] where seen.insert(hit.id).inserted { out.append(hit) }
        let lower = q.lowercased()
        // Exact titles first, then titles that start with the query, keeping archive order otherwise.
        return Array(
            out.enumerated().sorted { a, b in
                let ra = Self.rank(a.element.title, lower)
                let rb = Self.rank(b.element.title, lower)
                return ra != rb ? ra < rb : a.offset < b.offset
            }.map(\.element).prefix(limit))
    }

    private static func rank(_ title: String, _ query: String) -> Int {
        let t = title.lowercased()
        if t == query { return 0 }
        if t.hasPrefix(query) { return 1 }
        return 2
    }

    /// An article whose title is exactly `title` (case-insensitive), or "Title, Region" when
    /// only a disambiguated one exists.
    func article(titled title: String, preferring archiveID: String? = nil) -> ArticleRef? {
        let lower = title.lowercased()
        let hits = suggest(title, limit: 12).sorted { ($0.archiveID == archiveID ? 0 : 1) < ($1.archiveID == archiveID ? 0 : 1) }
        if let exact = hits.first(where: { $0.title.lowercased() == lower }) {
            return ArticleRef(archiveID: exact.archiveID, path: exact.path, title: exact.title)
        }
        if let qualified = hits.first(where: { $0.title.lowercased().hasPrefix(lower + ",") }) {
            return ArticleRef(archiveID: qualified.archiveID, path: qualified.path, title: qualified.title)
        }
        return nil
    }

    func randomArticle(in archiveID: String) -> ArticleRef? {
        guard let archive = zim.archive(withID: archiveID), let path = archive.randomArticlePath() else { return nil }
        let title = archive.content(atPath: path)?.title ?? path
        return ArticleRef(archiveID: archiveID, path: path, title: title)
    }

    /// A random article with a picture and a real opening paragraph, for the Library home.
    func featuredArticle(in archiveID: String, attempts: Int = 10) -> FeaturedArticle? {
        var fallback: FeaturedArticle?
        for _ in 0..<attempts {
            guard let ref = randomArticle(in: archiveID),
                let content = zim.archive(withID: archiveID)?.content(atPath: ref.path)
            else { continue }
            let html = String(decoding: content.data, as: UTF8.self)
            let excerpt = Self.excerpt(fromHTML: html)
            guard excerpt.count > 160 else { continue }
            let image = leadImage(archiveID: archiveID, articlePath: ref.path, html: html)
            let featured = FeaturedArticle(ref: ArticleRef(archiveID: archiveID, path: ref.path, title: content.title), excerpt: excerpt, image: image)
            if image != nil { return featured }
            if fallback == nil { fallback = featured }
        }
        return fallback
    }

    /// The first paragraph or two, clipped at a sentence near 320 characters.
    static func excerpt(fromHTML html: String, maxChars: Int = 320) -> String {
        let text = LibraryService.plainText(fromHTML: html)
        let paragraphs = text.split(separator: "\n").map(String.init).filter { $0.count > 60 }
        guard var out = paragraphs.first else { return "" }
        if out.count > maxChars {
            let clipped = out.prefix(maxChars)
            if let stop = clipped.lastIndex(of: "."), clipped.distance(from: clipped.startIndex, to: stop) > 120 {
                out = String(clipped[...stop])
            } else if let space = clipped.lastIndex(of: " ") {
                out = String(clipped[..<space]) + "…"
            }
        }
        return out
    }

    /// The first sizeable image in an article, as image data.
    func leadImage(archiveID: String, articlePath: String, html: String) -> Data? {
        guard let body = html.range(of: "<body") else { return nil }
        let pattern = #"<img\b[^>]*\bsrc="([^"]+)"[^>]*>"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = html as NSString
        let start = NSRange(body.lowerBound..., in: html).location
        for m in re.matches(in: html, range: NSRange(location: start, length: ns.length - start)).prefix(12) {
            let tag = ns.substring(with: m.range)
            if let w = Self.attribute("width", in: tag).flatMap(Int.init), w < 140 { continue }
            if tag.contains("mwe-math") || tag.contains(".svg") { continue }
            let src = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
            guard let base = ZimSchemeHandler.url(archiveID: archiveID, path: articlePath),
                let resolved = URL(string: src, relativeTo: base)?.absoluteURL,
                let (resolvedArchive, path) = ArticleRenderer.article(from: resolved),
                let data = zim.archive(withID: resolvedArchive)?.content(atPath: path)?.data, data.count > 2_000
            else { continue }
            return data
        }
        return nil
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let r = tag.range(of: #"\b\#(name)="([^"]*)""#, options: .regularExpression) else { return nil }
        return String(tag[r]).components(separatedBy: "\"").dropFirst().first
    }
}

@MainActor
extension LibraryService {
    func archiveInfo() -> [LibraryArchiveInfo] {
        openItems.map { item in
            let archive = zim.archive(withID: item.id)
            return LibraryArchiveInfo(
                id: item.id,
                name: homeName(item),
                edition: edition(archiveID: item.id),
                summary: archive?.metadataNamed("Description"),
                articleCount: archive?.articleCount() ?? 0,
                illustration: archive?.illustrationPNG(),
                mainPath: archive?.mainPagePath())
        }
    }

    /// "Wikipedia", or "Wikipedia · Deutsch" when there's more than one language of it.
    private func homeName(_ item: (id: String, title: String, path: URL)) -> String {
        let name = displayName(archiveID: item.id)
        let wikipedias = openItems.filter { Self.isWikipedia(title: $0.title, file: $0.path) }
        guard name == "Wikipedia", Set(wikipedias.compactMap { Self.language(ofFile: $0.path) }).count > 1,
            let language = Self.language(ofFile: item.path)
        else { return name }
        return "Wikipedia · \(LanguageName.native(language))"
    }

    /// The archive to feature on the Library home: Wikipedia when present, in the Library's
    /// language when there's more than one.
    var primaryArchiveID: String? {
        let wikipedias = openItems.filter { Self.isWikipedia(title: $0.title, file: $0.path) }
        let chosen = PreferencesStore.shared.prefs.libraryLanguage
        return (wikipedias.first { Self.language(ofFile: $0.path) == chosen } ?? wikipedias.first)?.id ?? openItems.first?.id
    }
}
