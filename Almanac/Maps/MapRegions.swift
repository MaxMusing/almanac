import Foundation

/// The catalog's map packs as people look for them: grouped by continent, named by place,
/// and filtered by what they type.
enum MapRegions {
    struct Group: Identifiable {
        var continent: String
        var items: [CatalogLibraryItem]
        var id: String { continent }
    }

    static func packs(in catalog: Catalog) -> [CatalogLibraryItem] {
        catalog.library.filter { $0.source == "pmtiles" }
    }

    /// The country a part of a country is in ("Canada" for Ontario); nil for whole countries,
    /// continents and the world.
    static func place(of item: CatalogLibraryItem) -> String? {
        guard let region = item.map?.region, region.countries.count == 1 else { return nil }
        let country = countryName(region.countries[0])
        return country == item.name ? nil : country
    }

    static func countryName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forRegionCode: code) ?? code
    }

    /// "Canada · Streets and places", the line under a pack's name.
    static func detail(of item: CatalogLibraryItem) -> String? {
        let parts = [place(of: item), item.description].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Packs by continent, the given one first, then alphabetically. Within a continent the
    /// whole-continent pack leads, then places sort by country so a country's parts stay together.
    static func grouped(_ items: [CatalogLibraryItem], matching query: String = "", firstContinent: String? = nil) -> [Group] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        var byContinent: [String: [CatalogLibraryItem]] = [:]
        for item in items {
            guard let region = item.map?.region, matches(item, words: words) else { continue }
            byContinent[region.continent, default: []].append(item)
        }
        let continents = byContinent.keys.sorted { a, b in
            a == firstContinent || (b != firstContinent && a < b)
        }
        return continents.map { continent in
            Group(continent: continent, items: (byContinent[continent] ?? []).sorted { sortKey($0) < sortKey($1) })
        }
    }

    private static func sortKey(_ item: CatalogLibraryItem) -> String {
        let region = item.map?.region
        if region?.countries.isEmpty ?? true { return "" }
        guard let place = place(of: item) else { return item.name.lowercased() }
        return "\(place.lowercased()) \(item.name.lowercased())"
    }

    /// Every typed word starts a word of the pack's name, country or continent.
    static func matches(_ item: CatalogLibraryItem, words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let region = item.map?.region
        let haystack = ([item.name, region?.continent ?? ""] + (region?.countries.map(countryName) ?? []))
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let names = haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return words.allSatisfy { word in
            let word = word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return names.contains { $0.hasPrefix(word) }
        }
    }
}
