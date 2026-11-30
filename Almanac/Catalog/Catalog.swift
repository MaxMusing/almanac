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
}

/// A map pack: a prebuilt PMTiles file at `url`, or, with `extract`, the part of the pinned
/// remote build at `url` that the app downloads with range requests.
struct CatalogMapPack: Codable, Sendable {
    var url: String
    var extract: MapExtract?
    var sourceBytes: Int64?
    var etag: String?
    /// The whole pack, when it has been built and hashed.
    var sha256: String?
    /// The pack's header and directories, which pin every tile's size and place.
    var indexSha256: String?
    var overview: Bool?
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
