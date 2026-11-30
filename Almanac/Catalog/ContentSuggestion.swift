import Foundation

/// Picks the one Wikipedia language and the one map region to suggest, from the Mac's own
/// settings: the preferred languages, the time zone and the region. It never asks for location.
enum ContentSuggestion {
    // MARK: Library language

    /// The catalog's Wikipedias, one per language: English first, then by English name.
    static func wikipedias(in catalog: Catalog) -> [CatalogLibraryItem] {
        catalog.library.filter(\.isWikipedia).sorted { a, b in
            let (x, y) = (a.wikipediaLanguage, b.wikipediaLanguage)
            if (x == "en") != (y == "en") { return x == "en" }
            return LanguageName.english(x) < LanguageName.english(y)
        }
    }

    /// The first preferred language the catalog has, else English.
    static func language(preferred: [String], available: Set<String>) -> String {
        for identifier in preferred {
            let code = languageCode(identifier)
            if available.contains(code) { return code }
        }
        return "en"
    }

    /// The Wikipedia to suggest for these preferred languages (`Locale.preferredLanguages`).
    static func wikipedia(in catalog: Catalog, preferred: [String] = Locale.preferredLanguages) -> CatalogLibraryItem? {
        let items = wikipedias(in: catalog)
        let code = language(preferred: preferred, available: Set(items.map(\.wikipediaLanguage)))
        return items.first { $0.wikipediaLanguage == code } ?? items.first
    }

    /// "de" from "de-CH", "zh" from "zh-Hans-CN"; old and macro codes map to the ones Wikipedia uses.
    static func languageCode(_ identifier: String) -> String {
        let code = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
        return languageAliases[code] ?? code
    }

    private static let languageAliases = ["no": "nb", "nn": "nb", "iw": "he", "in": "id", "fil": "tl"]

    // MARK: Map region

    /// The map pack to suggest: the one for this time zone, else the main one for this region's
    /// country, else the world overview.
    static func mapRegion(
        in catalog: Catalog, timeZone: String = TimeZone.current.identifier, region: String? = Locale.current.region?.identifier
    ) -> CatalogLibraryItem? {
        let packs = catalog.library.filter { $0.map?.region != nil }
        if let hit = packs.first(where: { $0.map?.region?.timeZones?.contains(timeZone) == true }) { return hit }
        if let country = region?.uppercased() {
            let inCountry = packs.filter { $0.map?.region?.countries.contains(country) == true }
            if let hit = inCountry.first(where: { $0.map?.region?.primary == true }) ?? inCountry.first { return hit }
        }
        return worldMap(in: catalog)
    }

    /// The small whole-world map every region draws on top of.
    static func worldMap(in catalog: Catalog) -> CatalogLibraryItem? {
        catalog.library.first { $0.source == "pmtiles" && $0.map?.overview == true }
    }
}

/// Language names for the Library: the native name first ("Deutsch"), English second.
enum LanguageName {
    static func native(_ code: String) -> String {
        let locale = Locale(identifier: code)
        guard let name = locale.localizedString(forLanguageCode: code) else { return english(code) }
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    static func english(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    /// "Deutsch · German", or just "English".
    static func label(_ code: String) -> String {
        let (native, english) = (native(code), english(code))
        return native == english ? native : "\(native) · \(english)"
    }
}
