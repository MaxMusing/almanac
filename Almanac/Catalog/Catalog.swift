import Foundation

struct Catalog: Codable, Sendable {
    var version: Int
    var minMemoryGB: Int
    var models: [CatalogModel]
    var library: [CatalogLibraryItem]
    var mapAssets: CatalogMapAssets?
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
}

extension CatalogLibraryItem {
    /// A Wikipedia in one language: a choice between text only and with images.
    var isWikipedia: Bool { source == "kiwix" && chooseOne != nil }

    /// The language of a Wikipedia; the original entry is English.
    var wikipediaLanguage: String { language ?? "en" }

    /// Every edition this item can install, for spotting one already on disk.
    var variants: [CatalogZimVariant] {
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

struct CatalogZimVariant: Codable, Sendable {
    var kiwixName: String
    var flavour: String
    var bytes: Int64
    var label: String?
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

    static func recommendedModel(forMemoryGB memory: Int, catalog: Catalog = bundled()) -> CatalogModel {
        let scored: [(CatalogModel, Int)] = catalog.models.compactMap { model in
            let best = model.recommendedFor.filter { $0 <= memory }.max()
            return best.map { (model, $0) }
        }
        return scored.max(by: { $0.1 < $1.1 })?.0 ?? catalog.models[0]
    }
}
