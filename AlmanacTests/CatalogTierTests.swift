import XCTest

@testable import Almanac

/// One recommended model per Mac memory tier, one alternate on big Macs, and retired models that
/// stay usable where they're installed.
final class CatalogTierTests: XCTestCase {
    private let catalog = CatalogStore.bundled()

    private func recommended(_ memory: Int) -> String {
        CatalogStore.recommendedModel(forMemoryGB: memory, catalog: catalog).id
    }

    private func model(_ id: String, bytes: Int64, recommendedFor: [Int], retired: Bool? = nil) -> CatalogModel {
        CatalogModel(
            id: id, name: id, engine: "mlx", recommendedFor: recommendedFor, bytes: bytes,
            hf: .init(repo: "r/\(id)", revision: "abc"), files: [], retired: retired)
    }

    func testOneModelPerTier() {
        let expected: [(Int, String)] = [
            (16, "qwen3.5-9b"), (18, "qwen3.5-9b"), (24, "qwen3.5-9b"),
            (32, "qwen3.6-35b-a3b"), (36, "qwen3.6-35b-a3b"), (48, "qwen3.6-35b-a3b"), (64, "qwen3.6-35b-a3b"),
            (96, "qwen3.5-122b-a10b"), (128, "qwen3.5-122b-a10b"), (192, "qwen3.5-122b-a10b"),
        ]
        for (memory, id) in expected {
            XCTAssertEqual(recommended(memory), id, "\(memory) GB")
        }
    }

    func testRecommendedModelsFitTheirMac() {
        for memory in ModelFit.macMemorySizes where memory >= catalog.minMemoryGB {
            let model = CatalogStore.recommendedModel(forMemoryGB: memory, catalog: catalog)
            XCTAssertTrue(ModelFit(model, physicalBytes: UInt64(memory) << 30).fits, "\(memory) GB")
        }
    }

    func testRetiredModelsAreNeverRecommended() {
        XCTAssertTrue(catalog.models.contains { $0.isRetired })
        for memory in ModelFit.macMemorySizes {
            XCTAssertFalse(CatalogStore.recommendedModel(forMemoryGB: memory, catalog: catalog).isRetired, "\(memory) GB")
        }
        var test = catalog
        test.models = [model("old", bytes: 1 << 30, recommendedFor: [16], retired: true), model("new", bytes: 2 << 30, recommendedFor: [16])]
        XCTAssertEqual(CatalogStore.recommendedModel(forMemoryGB: 16, catalog: test).id, "new")
    }

    /// A tier's model that doesn't fit this Mac gives way to the tier below.
    func testRecommendationFallsBackToAModelThatFits() {
        var test = catalog
        test.models = [model("small", bytes: 6 << 30, recommendedFor: [16]), model("big", bytes: 30 << 30, recommendedFor: [24])]
        XCTAssertEqual(CatalogStore.recommendedModel(forMemoryGB: 24, catalog: test).id, "small")
        XCTAssertEqual(CatalogStore.recommendedModel(forMemoryGB: 48, catalog: test).id, "big")
    }

    func testRetiredDecodesAsFalseWhenMissing() throws {
        let json = """
            {"id": "m", "name": "M", "engine": "mlx", "recommendedFor": [16], "bytes": 1,
             "hf": {"repo": "r", "revision": "abc"}, "files": []}
            """
        let plain = try JSONDecoder().decode(CatalogModel.self, from: Data(json.utf8))
        XCTAssertFalse(plain.isRetired)
        XCTAssertNil(plain.blurb)
        let marked = json.replacingOccurrences(of: "\"files\"", with: "\"retired\": true, \"files\"")
        let retired = try JSONDecoder().decode(CatalogModel.self, from: Data(marked.utf8))
        XCTAssertTrue(retired.isRetired)
    }

    func testRetiredModelsAreOfferedOnlyWhenInstalled() {
        let retired = catalog.models.filter(\.isRetired).map(\.id)
        let fresh = CatalogStore.offeredModels(catalog: catalog) { _ in false }.map(\.id)
        XCTAssertTrue(Set(fresh).isDisjoint(with: retired))
        XCTAssertEqual(fresh.count, catalog.models.count - retired.count)
        let installed = CatalogStore.offeredModels(catalog: catalog) { retired.contains($0.id) }.map(\.id)
        XCTAssertEqual(installed, catalog.models.map(\.id))
    }

    func testOnboardingOrderPutsTheAlternateSecond() {
        let big = CatalogStore.modelChoices(forMemoryGB: 128, catalog: catalog) { _ in false }.map(\.id)
        XCTAssertEqual(Array(big.prefix(2)), ["qwen3.5-122b-a10b", "qwen3.6-35b-a3b"])
        let qwen35B = catalog.models.first { $0.id == "qwen3.6-35b-a3b" }!
        XCTAssertTrue(CatalogStore.isAlternate(qwen35B, forMemoryGB: 96, catalog: catalog))
        XCTAssertFalse(CatalogStore.isAlternate(qwen35B, forMemoryGB: 64, catalog: catalog))
        let small = CatalogStore.modelChoices(forMemoryGB: 16, catalog: catalog) { _ in false }.map(\.id)
        XCTAssertEqual(small.first, "qwen3.5-9b")
        XCTAssertFalse(small.contains("gemma-4-12b"))
        XCTAssertEqual(Set(small), Set(big))
    }

    func testEveryOfferedModelHasABlurb() {
        for model in catalog.models where !model.isRetired {
            XCTAssertFalse(model.blurb?.isEmpty ?? true, model.id)
        }
    }

    /// Every model on offer reads photos with the vision tower in its own weights, and pins the
    /// processor config the vision loader reads. Retired Gemma 4 stays text-only.
    func testEveryOfferedModelReadsImages() {
        for model in catalog.models where !model.isRetired {
            XCTAssertTrue(model.readsImages, model.id)
            let paths = Set(model.files.map(\.path))
            XCTAssertFalse(paths.isDisjoint(with: ["preprocessor_config.json", "processor_config.json"]), model.id)
        }
        for id in ["gemma-4-12b", "gemma-4-26b-a4b"] {
            XCTAssertEqual(catalog.models.first { $0.id == id }?.readsImages, false, id)
        }
    }

    func testVisionDecodesAsTextOnlyWhenMissing() throws {
        let json = """
            {"id": "m", "name": "M", "engine": "mlx", "recommendedFor": [16], "bytes": 1,
             "hf": {"repo": "r", "revision": "abc"}, "files": []}
            """
        XCTAssertFalse(try JSONDecoder().decode(CatalogModel.self, from: Data(json.utf8)).readsImages)
        let marked = json.replacingOccurrences(of: "\"files\"", with: "\"vision\": true, \"files\"")
        XCTAssertTrue(try JSONDecoder().decode(CatalogModel.self, from: Data(marked.utf8)).readsImages)
    }
}
