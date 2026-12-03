import Foundation

/// The Library onboarding recommends, picked for the space this Mac has, so nobody has to think
/// about what to install. Pure and deterministic: every signal is a parameter.
///
/// **Ranking.** Catalog items carry a hand-made rank (`CatalogLibraryItem.recommended`: a tier,
/// then `order` within it; ties keep catalog order), roughly by value per GB. The step-1 model
/// always comes first. The suggested map region and the packs around it rank through
/// `Catalog.recommendedMaps`. A Wikipedia ranks only in the Mac's language (English when the
/// catalog has none of its languages), and only ever as one copy. At its rank it's the `default`
/// edition (text only) when that fits without crowding out anything else ranked before the LARGE
/// tier (the model, the essentials and every SMALL and MEDIUM item, with text, within `allowed`),
/// else the summaries ("mini") if they fit where they stand, else it's skipped. A language
/// without summaries has nothing to fall back to, so there text is picked whenever it fits where
/// it stands, as for any item. At its `upgrade` rank the pick moves
/// up to the largest bigger edition whose extra bytes fit (summaries → text only → with images).
/// An edition already on this Mac costs nothing and is kept, and can still be upgraded.
///
/// English-only items (WikiMed, iFixit, Wikivoyage and the like) are recommended in every
/// language, in the same order: survival and how-to guides have no equivalent in most languages,
/// and the model reads English and answers in the user's language. Only Wikipedia follows the
/// language.
///
/// **Budget.** Downloads may take half the free space and must leave 50 GB free:
/// `allowed = min(free / 2, free − 50 GB)`, at least 0 (decimal GB, as `Format.bytes` shows them).
/// The ALWAYS tier is the floor: it's recommended whole whenever it fits in `free − 50 GB`, even
/// past the half. When it doesn't, nothing is picked (`insufficientSpace`) and onboarding says
/// so. Every other item is added in rank order when the running total plus its size stays within
/// `allowed`; one that doesn't fit is skipped and later, smaller ones still get their turn.
/// Anything already on this Mac costs nothing and is always kept.
struct RecommendedLibrary {
    /// One Library item to get, in priority order.
    struct Pick {
        var item: CatalogLibraryItem
        /// A Wikipedia's edition (a `chooseOne` key: "mini", "text" or "images"); nil for other items.
        var variant: String?
        var tier: RecommendedTier
        /// What it adds to the download: 0 when it's already on this Mac.
        var bytes: Int64

        var id: String { item.id }
    }

    /// A place in the ranked list, before the budget is applied.
    struct Ranked {
        var item: CatalogLibraryItem
        var variant: String?
        var tier: RecommendedTier
        /// A Wikipedia's edition with images, replacing the text-only pick.
        var isUpgrade = false
    }

    /// The recommendation as the Library pickers show it.
    struct Selection: Equatable {
        var language: String
        /// "text", "images", "test" (the English sample) or "none".
        var wikipediaKey: String
        var extras: Set<String>
        var maps: Set<String>
    }

    /// The step-1 model, and what it adds to the download (0 when it's on this Mac).
    var model: CatalogModel
    var modelBytes: Int64
    /// Library items in priority order, which is also the order they download in.
    var picks: [Pick]
    var freeBytes: Int64
    /// What the ALWAYS tier (with the model) needs to download.
    var essentialBytes: Int64
    /// The Wikipedia for the Mac's language.
    var wikipedia: CatalogLibraryItem?
    /// The language's Wikipedia didn't fit.
    var wikipediaSkipped: Bool
    /// Not even the ALWAYS tier fits while leaving 50 GB free: nothing is picked.
    var insufficientSpace: Bool
    /// The suggested map region (the world map when no region matches).
    var region: CatalogLibraryItem?

    var totalDownloadBytes: Int64 { modelBytes + picks.reduce(Int64(0)) { $0 + $1.bytes } }

    // MARK: Budget

    static let gigabyte: Int64 = 1_000_000_000
    /// Space that must stay free after every download.
    static let keepFree: Int64 = 50 * gigabyte
    /// Packs near the suggested region, when the catalog doesn't say.
    static let defaultNearbyLimit = 6

    /// Free space after downloads never drops below `keepFree`.
    static func room(freeBytes: Int64) -> Int64 { max(0, freeBytes - keepFree) }

    /// What the recommendation may download: half the free space, within `room`.
    static func allowance(freeBytes: Int64) -> Int64 { max(0, min(max(0, freeBytes) / 2, room(freeBytes: freeBytes))) }

    // MARK: Choosing

    /// - Parameters:
    ///   - freeBytes: free space on the data volume (`SystemMemory.freeDiskBytes`).
    ///   - preferredLanguages: `Locale.preferredLanguages`, with a language already chosen first.
    ///   - timeZone, region: the Mac's time zone and region, for the map region.
    ///   - toDownload: what's left to download of an item (with a Wikipedia's `chooseOne` key):
    ///     0 when it's on this Mac (see `remainingBytes`).
    static func choose(
        catalog: Catalog, model: CatalogModel, modelInstalled: Bool, freeBytes: Int64,
        preferredLanguages: [String], timeZone: String, region: String?,
        toDownload: (CatalogLibraryItem, String?) -> Int64
    ) -> RecommendedLibrary {
        let wikipedia = ContentSuggestion.wikipedia(in: catalog, preferred: preferredLanguages)
        let mapRegion = ContentSuggestion.mapRegion(in: catalog, timeZone: timeZone, region: region)
        // A Wikipedia edition already on this Mac (the largest, if several) is the one it keeps.
        let order = ranked(catalog: catalog, wikipedia: wikipedia, region: mapRegion).map { entry in
            var entry = entry
            if entry.item.isWikipedia, !entry.isUpgrade,
                let here = editions(of: entry.item).last(where: { toDownload(entry.item, $0) == 0 })
            {
                entry.variant = here
            }
            return entry
        }
        func cost(_ entry: Ranked) -> Int64 {
            max(0, toDownload(entry.item, entry.variant))
        }
        let modelBytes = modelInstalled ? 0 : max(0, model.bytes)
        var result = RecommendedLibrary(
            model: model, modelBytes: modelBytes, picks: [], freeBytes: freeBytes, essentialBytes: 0,
            wikipedia: wikipedia, wikipediaSkipped: false, insufficientSpace: false, region: mapRegion)

        let essentials = order.filter { $0.tier == .always }
        result.essentialBytes = modelBytes + essentials.reduce(Int64(0)) { $0 + cost($1) }
        if result.essentialBytes > room(freeBytes: freeBytes) {
            // Too little room for the minimum: pick nothing new, keep what's on this Mac.
            result.insufficientSpace = true
            result.picks = order.filter { !$0.isUpgrade && cost($0) == 0 }
                .map { Pick(item: $0.item, variant: $0.variant, tier: $0.tier, bytes: 0) }
            result.wikipediaSkipped = isSkipped(wikipedia, from: result.picks)
            return result
        }

        let allowed = allowance(freeBytes: freeBytes)
        // Everything ranked before the LARGE tier except Wikipedia: the model, the essentials, and
        // every guide and book in the SMALL and MEDIUM tiers.
        let beforeLarge =
            result.essentialBytes
            + order.filter { $0.tier != .always && $0.tier < .large && !$0.isUpgrade && !$0.item.isWikipedia }.reduce(Int64(0)) { $0 + cost($1) }
        var total = result.essentialBytes
        result.picks = essentials.map { Pick(item: $0.item, variant: $0.variant, tier: $0.tier, bytes: cost($0)) }
        for entry in order where entry.tier != .always {
            if entry.isUpgrade {
                // The largest bigger edition whose extra fits replaces the pick: never a second copy.
                guard let i = result.picks.firstIndex(where: { $0.id == entry.item.id }), let current = result.picks[i].variant
                else { continue }
                let size = bytes(of: entry.item, variant: current)
                for key in editions(of: entry.item).reversed() where bytes(of: entry.item, variant: key) > size {
                    let full = max(0, toDownload(entry.item, key))
                    guard total + full - result.picks[i].bytes <= allowed else { continue }
                    total += full - result.picks[i].bytes
                    result.picks[i].variant = key
                    result.picks[i].bytes = full
                    break
                }
                continue
            }
            if entry.item.isWikipedia, cost(entry) > 0 {
                // The default edition, else the largest smaller one that fits, else none. An edition
                // with a smaller one to fall back on must leave room for everything ranked before the
                // LARGE tier, so text never crowds out the guides while the summaries would not.
                let size = bytes(of: entry.item, variant: entry.variant)
                let fallbacks = Array(editions(of: entry.item).reversed().filter { bytes(of: entry.item, variant: $0) <= size })
                let pick = fallbacks.first { key in
                    let full = max(0, toDownload(entry.item, key))
                    return key == fallbacks.last ? total + full <= allowed : beforeLarge + full <= allowed
                }
                if let key = pick {
                    let full = max(0, toDownload(entry.item, key))
                    result.picks.append(Pick(item: entry.item, variant: key, tier: entry.tier, bytes: full))
                    total += full
                }
                continue
            }
            let price = cost(entry)
            guard price == 0 || total + price <= allowed else { continue }
            result.picks.append(Pick(item: entry.item, variant: entry.variant, tier: entry.tier, bytes: price))
            total += price
        }
        result.wikipediaSkipped = isSkipped(wikipedia, from: result.picks)
        return result
    }

    private static func isSkipped(_ wikipedia: CatalogLibraryItem?, from picks: [Pick]) -> Bool {
        guard let wikipedia else { return false }
        return !picks.contains { $0.id == wikipedia.id }
    }

    /// Every rankable item for this language and region, in priority order, before the budget.
    static func ranked(catalog: Catalog, wikipedia: CatalogLibraryItem?, region: CatalogLibraryItem?) -> [Ranked] {
        var slots: [(rank: CatalogRank, seq: Int, entries: [Ranked])] = []
        for (seq, item) in catalog.library.enumerated() {
            guard let recommended = item.recommended else { continue }
            if item.isWikipedia {
                guard item.id == wikipedia?.id, let base = baseKey(item) else { continue }
                slots.append((recommended.rank, seq, [Ranked(item: item, variant: base, tier: recommended.tier)]))
                if let upgrade = recommended.upgrade {
                    slots.append((upgrade, seq, [Ranked(item: item, variant: nil, tier: upgrade.tier, isUpgrade: true)]))
                }
            } else {
                slots.append((recommended.rank, seq, [Ranked(item: item, variant: nil, tier: recommended.tier)]))
            }
        }
        let maps = catalog.recommendedMaps
        if let rank = maps?.region, let region {
            slots.append((rank, catalog.library.count, [Ranked(item: region, variant: nil, tier: rank.tier)]))
        }
        if let rank = maps?.nearby, let region {
            let limit = maps?.nearbyLimit ?? defaultNearbyLimit
            let packs = nearby(region, in: catalog, limit: limit)
            slots.append((rank, catalog.library.count + 1, packs.map { Ranked(item: $0, variant: nil, tier: rank.tier) }))
        }
        slots.sort { a, b in (a.rank.tier, a.rank.order, a.seq) < (b.rank.tier, b.rank.order, b.seq) }
        var seen: Set<String> = []
        var out: [Ranked] = []
        for entry in slots.flatMap({ $0.entries }) {
            let key = entry.isUpgrade ? "\(entry.item.id)+upgrade" : entry.item.id
            guard seen.insert(key).inserted else { continue }
            out.append(entry)
        }
        return out
    }

    /// The edition a Wikipedia is recommended in when it fits: its `default` (text only).
    private static func baseKey(_ item: CatalogLibraryItem) -> String? {
        if let key = item.default, item.chooseOne?[key] != nil { return key }
        return editions(of: item).last
    }

    /// A Wikipedia's editions (`chooseOne` keys), smallest first: "mini", "text", "images".
    static func editions(of item: CatalogLibraryItem) -> [String] {
        (item.chooseOne ?? [:]).sorted { ($0.value.bytes, $0.key) < ($1.value.bytes, $1.key) }.map { $0.key }
    }

    /// The size of an item, or of a Wikipedia's edition ("test" is the English sample).
    static func bytes(of item: CatalogLibraryItem, variant: String?) -> Int64 {
        guard let variant else { return max(0, item.bytes ?? 0) }
        if variant == "test" { return item.testVariant?.bytes ?? 0 }
        return item.chooseOne?[variant]?.bytes ?? 0
    }

    /// What's left to download of a Library file item, given which files are on this Mac
    /// (`existing`): a Wikipedia's edition (by `chooseOne` key, or "test"), the missing files of an
    /// item made of several (`members`), and nothing for one that's here, even as an earlier,
    /// smaller edition (WikiMed's "mini" keeps working; Settings offers the current one).
    /// Map packs are the caller's to check.
    static func remainingBytes(of item: CatalogLibraryItem, variant key: String?, existing: (CatalogZimVariant) -> Bool) -> Int64 {
        if item.chooseOne != nil {
            guard let key, let variant = key == "test" ? item.testVariant : item.chooseOne?[key] else { return 0 }
            return existing(variant) ? 0 : max(0, variant.bytes)
        }
        let state = item.installState(existing: existing)
        switch state {
        case .installed, .earlier: return 0
        case .partial: return state.missingBytes
        case .notInstalled: return max(0, item.bytes ?? 0)
        }
    }

    // MARK: Map packs nearby

    /// Packs on the same continent as `region`, nearest first by the distance between the
    /// centres of their areas (ties by id). Leaves out whole continents, packs inside `region`
    /// (a city within its province) and packs onboarding doesn't offer.
    static func nearby(_ region: CatalogLibraryItem, in catalog: Catalog, limit: Int) -> [CatalogLibraryItem] {
        guard let home = region.map?.region, let box = region.map?.recipe?.bbox, box.count == 4, limit > 0 else { return [] }
        let origin = Self.centre(box)
        let candidates: [(item: CatalogLibraryItem, distance: Double)] = MapRegions.packs(in: catalog).compactMap { item in
            guard item.id != region.id, item.onboarding != false, let place = item.map?.region,
                place.continent == home.continent, !place.countries.isEmpty,
                let other = item.map?.recipe?.bbox, other.count == 4, !Self.contains(box, other)
            else { return nil }
            return (item, Self.distance(origin, Self.centre(other)))
        }
        return candidates.sorted { ($0.distance, $0.item.id) < ($1.distance, $1.item.id) }.prefix(limit).map { $0.item }
    }

    private static func centre(_ box: [Double]) -> (lon: Double, lat: Double) {
        ((box[0] + box[2]) / 2, (box[1] + box[3]) / 2)
    }

    private static func contains(_ outer: [Double], _ inner: [Double]) -> Bool {
        outer[0] <= inner[0] && outer[1] <= inner[1] && outer[2] >= inner[2] && outer[3] >= inner[3]
    }

    /// Great-circle distance in radians.
    private static func distance(_ a: (lon: Double, lat: Double), _ b: (lon: Double, lat: Double)) -> Double {
        let rad = Double.pi / 180
        let dLat = (b.lat - a.lat) * rad
        let dLon = (b.lon - a.lon) * rad
        let h = pow(sin(dLat / 2), 2) + cos(a.lat * rad) * cos(b.lat * rad) * pow(sin(dLon / 2), 2)
        return 2 * asin(min(1, sqrt(h)))
    }

    // MARK: Pickers and downloads

    /// The picks as the Library pickers show them, so Customize opens on exactly these.
    var selection: Selection {
        let wiki = wikipedia.flatMap { wiki in picks.first { $0.id == wiki.id } }
        let rest = picks.filter { !$0.item.isWikipedia }
        return Selection(
            language: wikipedia?.wikipediaLanguage ?? "en",
            wikipediaKey: wiki?.variant ?? "none",
            extras: Set(rest.filter { $0.item.source != "pmtiles" }.map(\.id)),
            maps: Set(rest.filter { $0.item.source == "pmtiles" }.map(\.id)))
    }

    /// What a selection downloads, with the model's share: the total the pickers show.
    static func downloadBytes(
        of selection: Selection, catalog: Catalog, modelBytes: Int64, toDownload: (CatalogLibraryItem, String?) -> Int64
    ) -> Int64 {
        var total = modelBytes
        if selection.wikipediaKey != "none",
            let wiki = ContentSuggestion.wikipedias(in: catalog).first(where: { $0.wikipediaLanguage == selection.language })
        {
            total += max(0, toDownload(wiki, selection.wikipediaKey))
        }
        for item in catalog.library where selection.extras.contains(item.id) || selection.maps.contains(item.id) {
            total += max(0, toDownload(item, nil))
        }
        return total
    }

    /// A selection as downloads, in priority order: ranked items by rank (a Wikipedia at its
    /// text-only place, whichever edition), then the rest in catalog order.
    static func downloads(for selection: Selection, catalog: Catalog, region: CatalogLibraryItem?) -> [LibraryQueue.Entry] {
        let wiki = ContentSuggestion.wikipedias(in: catalog).first { $0.wikipediaLanguage == selection.language }
        let order = ranked(catalog: catalog, wikipedia: wiki, region: region).filter { !$0.isUpgrade }.map(\.item.id)
        var entries: [LibraryQueue.Entry] = []
        if let wiki, selection.wikipediaKey != "none" {
            entries.append(.init(id: wiki.id, variant: selection.wikipediaKey))
        }
        for item in catalog.library where selection.extras.contains(item.id) || selection.maps.contains(item.id) {
            entries.append(.init(id: item.id))
        }
        let position = { (id: String) -> Int in order.firstIndex(of: id) ?? order.count }
        return entries.enumerated().sorted { a, b in
            (position(a.element.id), a.offset) < (position(b.element.id), b.offset)
        }.map(\.element)
    }

    // MARK: Words

    /// One line of what the recommended Library holds: a name, and what it's for.
    struct Line: Equatable, Sendable {
        var title: String
        var detail: String?
    }

    /// What's in it, in download order: the model (when it isn't on this Mac yet), each Library
    /// item with its one-line description, then the maps as one line.
    var contents: [Line] {
        var lines: [Line] = modelBytes > 0 ? [Line(title: model.name, detail: Self.modelDetail)] : []
        for pick in picks where pick.item.source != "pmtiles" {
            let title = pick.item.isWikipedia ? Self.wikipediaName(pick.item, variant: pick.variant) : pick.item.name
            lines.append(Line(title: title, detail: pick.item.description))
        }
        if let maps = mapsLine { lines.append(maps) }
        return lines
    }

    static let modelDetail = "Your model, which answers right on this Mac"

    /// "Maps: the world, plus Southern Ontario and nearby regions".
    private var mapsLine: Line? {
        let maps = picks.filter { $0.item.source == "pmtiles" }
        guard !maps.isEmpty else { return nil }
        let world = maps.first { $0.item.map?.overview == true }
        let place = maps.first { $0.id == region?.id && $0.item.map?.overview != true }
        if let place {
            let nearby = maps.contains { $0.id != place.id && $0.item.map?.overview != true }
            let area = "\(place.item.name)\(nearby ? " and nearby regions" : "")"
            return Line(title: "Maps", detail: world != nil ? "The world, plus \(area)" : area)
        }
        if let world, maps.count == 1 { return Line(title: world.item.name, detail: world.item.description) }
        return Line(title: "Maps", detail: Self.list(maps.map(\.item.name)))
    }

    /// "Wikipedia needs about 14 GB. Add it in Customize." when not even its smallest edition fit.
    var wikipediaNote: String? {
        guard wikipediaSkipped, !insufficientSpace, let wiki = wikipedia, let smallest = Self.editions(of: wiki).first else { return nil }
        let size = Self.about(Self.bytes(of: wiki, variant: smallest))
        return "\(Self.wikipediaName(wiki, variant: nil)) needs about \(size). Add it in Customize."
    }

    /// Shown instead of the recommendation when there's too little room.
    var insufficientNote: String {
        let needed = essentialBytes + Self.keepFree
        return "Almanac needs about \(Self.about(needed)) free: \(Self.about(essentialBytes)) to download, "
            + "and \(Self.about(Self.keepFree)) left for this Mac. It has \(Format.bytes(freeBytes)) free."
    }

    /// "Wikipedia", "Spanish Wikipedia", "Wikipedia (summaries)", "Wikipedia (with images)".
    static func wikipediaName(_ item: CatalogLibraryItem, variant: String?) -> String {
        let language = item.wikipediaLanguage == "en" ? "" : LanguageName.english(item.wikipediaLanguage) + " "
        let name = "\(language)Wikipedia"
        guard let variant, variant != baseKey(item), let label = item.chooseOne?[variant]?.label else { return name }
        return "\(name) (\(label.lowercased()))"
    }

    /// "53 GB" for 52.7 GB: whole gigabytes from 10 GB up, else `Format.bytes`.
    static func about(_ bytes: Int64) -> String {
        guard bytes >= 10 * gigabyte else { return Format.bytes(bytes) }
        return "\(Int((Double(bytes) / Double(gigabyte)).rounded())) GB"
    }

    /// "A", "A and B", "A, B, and C".
    static func list(_ parts: [String]) -> String {
        switch parts.count {
        case 0: return ""
        case 1: return parts[0]
        case 2: return "\(parts[0]) and \(parts[1])"
        default: return parts.dropLast().joined(separator: ", ") + ", and " + parts[parts.count - 1]
        }
    }

    // MARK: Table

    /// One compact line per pick, for checking the ranking against the real catalog
    /// (`RecommendedLibraryTests.testPrintsTheTable`).
    var table: [String] {
        var lines = ["free \(Format.bytes(freeBytes)) · allowed \(Format.bytes(Self.allowance(freeBytes: freeBytes)))"]
        lines.append("  model \(model.id) \(Format.bytes(modelBytes))")
        for pick in picks {
            lines.append("  \(pick.tier.rawValue) \(pick.id)\(pick.variant.map { " (\($0))" } ?? "") \(Format.bytes(pick.bytes))")
        }
        lines.append(
            "  total \(Format.bytes(totalDownloadBytes)) · left \(Format.bytes(freeBytes - totalDownloadBytes))"
                + (wikipediaSkipped ? " · wikipedia skipped" : "") + (insufficientSpace ? " · NOT ENOUGH SPACE" : ""))
        return lines
    }
}
