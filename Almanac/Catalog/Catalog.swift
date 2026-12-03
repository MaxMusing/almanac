import Foundation

struct Catalog: Codable, Sendable {
    var version: Int
    var minMemoryGB: Int
    var models: [CatalogModel]
    var library: [CatalogLibraryItem]
    var mapAssets: CatalogMapAssets?
    /// Where the suggested map region and the packs around it rank in the recommended Library.
    var recommendedMaps: CatalogRecommendedMaps?
}

struct CatalogModel: Codable, Identifiable, Sendable {
    var id: String
    var name: String
    var engine: String
    var recommendedFor: [Int]
    var alternativeFor: [Int]?
    var bytes: Int64
    var hf: HFRef
    var files: [CatalogFile]
    /// Memory a Mac needs for this model, when the rule in `ModelFit` doesn't suit it.
    var minMemoryGB: Int? = nil
    /// One line for onboarding, in plain words.
    var blurb: String? = nil
    /// No longer offered: never recommended, and listed only where it's already installed, where
    /// it keeps working. Retire a model instead of deleting it so installs stay recognised.
    var retired: Bool? = nil
    /// Reads photos out of the box: a vision tower in the same weights, loaded by mlx-swift-lm's
    /// `VLMModelFactory`. Every model on offer must (`make catalog-check`); retired ones may not.
    var vision: Bool? = nil

    var isRetired: Bool { retired ?? false }
    var readsImages: Bool { vision ?? false }

    struct HFRef: Codable, Sendable {
        var repo: String
        var revision: String
    }
}

extension CatalogModel {
    /// Catalog files absent from `directory` or of the wrong size. Installs made before the
    /// catalog listed the config, tokenizer and chat template have only the weights.
    func missingFiles(in directory: URL) -> [CatalogFile] {
        files.filter { file in
            let url = directory.appendingPathComponent(file.path).resolvingSymlinksInPath()
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            else { return true }
            return file.bytes.map { $0 != size.int64Value } ?? false
        }
    }
}

struct CatalogFile: Codable, Sendable {
    var path: String
    var sha256: String?
    var bytes: Int64?
    var note: String?
    /// Map fonts: fetched only with packs that need one of these scripts. Nil means always.
    var scripts: [String]?
}

struct CatalogLibraryItem: Codable, Identifiable, Sendable {
    var id: String
    var name: String
    var required: Bool
    var source: String
    var chooseOne: [String: CatalogZimVariant]?
    var `default`: String?
    var testVariant: CatalogZimVariant?
    var kiwixName: String?
    var flavour: String?
    var bytes: Int64?
    var description: String?
    /// Map packs (`source == "pmtiles"`).
    var map: CatalogMapPack?
    /// Offered during onboarding; true when missing.
    var onboarding: Bool?
    /// The language of a Wikipedia offered in several (ISO 639-1, e.g. "de").
    var language: String?
    /// The section of Settings › Library it's listed in (e.g. "know-how"); nil for the main list.
    var group: String?
    /// The Library files of an item made of several (no `kiwixName` of its own): one row, one
    /// Get, one size and one Remove for all of them. `bytes` is their sum, for showing.
    var members: [CatalogZimVariant]?
    /// Earlier, smaller editions that still count as installed (WikiMed's "mini"): they keep
    /// working, and Settings offers the current one.
    var earlier: [CatalogZimVariant]?
    /// Where it ranks in the Library onboarding recommends (`RecommendedLibrary`); nil when it
    /// is never recommended.
    var recommended: CatalogRecommendation?
    /// Books and source texts that don't go out of date: citations never say their edition is old.
    var timeless: Bool? = nil
}

extension CatalogLibraryItem {
    /// A Wikipedia in one language: a choice between text only and with images.
    var isWikipedia: Bool { source == "kiwix" && chooseOne != nil }

    /// The language of a Wikipedia; the original entry is English.
    var wikipediaLanguage: String { language ?? "en" }

    /// Every edition this item can install (every file, for an item made of several), for
    /// spotting one already on disk.
    var variants: [CatalogZimVariant] {
        if let members { return members }
        if let chooseOne {
            return [testVariant].compactMap { $0 } + chooseOne.keys.sorted().compactMap { chooseOne[$0] }
        }
        return kiwixName.map { [CatalogZimVariant(kiwixName: $0, flavour: flavour ?? "", bytes: bytes ?? 0)] } ?? []
    }
}

/// A map pack: a prebuilt PMTiles file at `url` (hosted on Almanac's map release), or, with
/// `extract`, the part of the pinned remote build at `url` that the app downloads with range requests.
struct CatalogMapPack: Codable, Sendable {
    var url: String
    var extract: MapExtract?
    /// The area and zoom a hosted pack was cut to from the Protomaps build `sourceBuild`, for
    /// Scripts/update-maps.sh. The app downloads the whole file and never reads this.
    var recipe: MapExtract?
    /// The Protomaps daily build a hosted pack was cut from, e.g. "20261130".
    var sourceBuild: String?
    var sourceBytes: Int64?
    var etag: String?
    /// The whole pack, when it has been built and hashed.
    var sha256: String?
    /// The pack's header and directories, which pin every tile's size and place.
    var indexSha256: String?
    var overview: Bool?
    /// Where the pack is, for suggesting one and grouping the list.
    var region: CatalogMapRegion?
    /// Label scripts beyond Latin, Greek and Cyrillic whose fonts the pack needs (see `CatalogFile.scripts`).
    var scripts: [String]?
}

struct CatalogMapRegion: Codable, Hashable, Sendable {
    var continent: String
    /// ISO 3166-1 alpha-2 codes of the countries the pack covers; empty for a whole continent.
    var countries: [String]
    /// ISO 3166-2 code, for a pack that covers part of a country.
    var subdivision: String?
    /// IANA time zones for which this is the suggested pack.
    var timeZones: [String]?
    /// The pack suggested for its country when the time zone doesn't decide.
    var primary: Bool?
}

/// Fonts and sprites shared by every map pack, fetched with the first one.
struct CatalogMapAssets: Codable, Sendable {
    var base: String
    var files: [CatalogFile]
}

/// The tiers of the recommended Library, most valuable per GB first.
enum RecommendedTier: String, Codable, CaseIterable, Comparable, Sendable {
    /// The floor: what Almanac needs to be useful at all.
    case always
    case small
    case medium
    case large

    static func < (a: Self, b: Self) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// A place in the recommended Library: a tier, then `order` within it (lower first).
struct CatalogRank: Codable, Hashable, Sendable {
    var tier: RecommendedTier
    var order: Int
}

/// A Library item's place in the recommended Library. A Wikipedia ranks its text-only edition
/// here, and the edition with images as an `upgrade` that replaces it when the extra space fits.
struct CatalogRecommendation: Codable, Hashable, Sendable {
    var tier: RecommendedTier
    var order: Int
    var upgrade: CatalogRank?

    var rank: CatalogRank { CatalogRank(tier: tier, order: order) }
}

/// The map packs the recommended Library adds besides the ranked items: the suggested region
/// (`ContentSuggestion.mapRegion`) and up to `nearbyLimit` packs next to it on the same continent.
struct CatalogRecommendedMaps: Codable, Sendable {
    var region: CatalogRank?
    var nearby: CatalogRank?
    var nearbyLimit: Int?
}

struct CatalogZimVariant: Codable, Equatable, Sendable {
    var kiwixName: String
    var flavour: String
    var bytes: Int64
    var label: String?

    /// How its files are named, whatever the edition: `wikipedia_en_all_nopic_2026-10.zim`.
    var filePrefix: String { flavour.isEmpty ? "\(kiwixName)_" : "\(kiwixName)_\(flavour)_" }
}

enum CatalogStore {
    static func bundled() -> Catalog {
        let urls = [
            Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: nil),
            Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "catalog"),
            Bundle.main.resourceURL?.appendingPathComponent("catalog/catalog.json"),
            Bundle.main.resourceURL?.appendingPathComponent("catalog.json"),
        ].compactMap { $0 }
        for url in urls {
            if let data = try? Data(contentsOf: url),
                let cat = try? JSONDecoder().decode(Catalog.self, from: data)
            {
                return cat
            }
        }
        // Dev fallback: read from source tree when running unsigned local builds
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("catalog/catalog.json")
        if let data = try? Data(contentsOf: dev),
            let cat = try? JSONDecoder().decode(Catalog.self, from: data)
        {
            return cat
        }
        fatalError("catalog.json missing from bundle")
    }

    /// The model to suggest for a Mac with this much memory: the one recommended for the highest
    /// tier at or below it that fits (`ModelFit`), never a retired one.
    static func recommendedModel(forMemoryGB memory: Int, catalog: Catalog = bundled()) -> CatalogModel {
        let physicalBytes = UInt64(max(0, memory)) << 30
        let scored: [(CatalogModel, Int)] = catalog.models.compactMap { model in
            guard !model.isRetired, ModelFit(model, physicalBytes: physicalBytes).fits else { return nil }
            let best = model.recommendedFor.filter { $0 <= memory }.max()
            return best.map { (model, $0) }
        }
        return scored.max(by: { $0.1 < $1.1 })?.0 ?? catalog.models.first { !$0.isRetired } ?? catalog.models[0]
    }

    /// The models to list: every model that isn't retired, and retired ones only when installed.
    static func offeredModels(catalog: Catalog, installed: (CatalogModel) -> Bool) -> [CatalogModel] {
        catalog.models.filter { !$0.isRetired || installed($0) }
    }

    /// Whether `model` is the other choice offered next to this Mac's recommended model.
    static func isAlternate(_ model: CatalogModel, forMemoryGB memory: Int, catalog: Catalog) -> Bool {
        let recommended = recommendedModel(forMemoryGB: memory, catalog: catalog)
        guard model.id != recommended.id, let tier = recommended.recommendedFor.filter({ $0 <= memory }).max() else { return false }
        return !model.isRetired && model.alternativeFor?.contains(tier) == true
    }

    /// `offeredModels` in the order onboarding lists them: the recommended model, this Mac's
    /// alternate, then the rest in catalog order.
    static func modelChoices(forMemoryGB memory: Int, catalog: Catalog, installed: (CatalogModel) -> Bool) -> [CatalogModel] {
        let recommended = recommendedModel(forMemoryGB: memory, catalog: catalog)
        let offered = offeredModels(catalog: catalog, installed: installed)
        let ranks = offered.map { $0.id == recommended.id ? 0 : isAlternate($0, forMemoryGB: memory, catalog: catalog) ? 1 : 2 }
        return offered.indices.sorted { (ranks[$0], $0) < (ranks[$1], $1) }.map { offered[$0] }
    }
}
