import XCTest

@testable import Almanac

final class ModelFitTests: XCTestCase {
    private let gb: UInt64 = 1 << 30

    private func model(_ id: String) -> CatalogModel {
        CatalogStore.bundled().models.first { $0.id == id }!
    }

    func testCatalogModelsAgainstCommonMacs() {
        let expected: [(String, Int)] = [
            ("qwen3.5-9b", 8), ("gemma-4-12b", 16), ("gemma-4-26b-a4b", 24), ("qwen3.6-35b-a3b", 32),
            ("qwen3.5-122b-a10b", 96),
        ]
        for (id, needs) in expected {
            XCTAssertEqual(ModelFit(model(id), physicalBytes: 16 * gb).requiredGB, needs, id)
        }
        XCTAssertTrue(ModelFit(model("qwen3.5-9b"), physicalBytes: 16 * gb).fits)
        XCTAssertTrue(ModelFit(model("gemma-4-12b"), physicalBytes: 16 * gb).fits)
        XCTAssertFalse(ModelFit(model("gemma-4-26b-a4b"), physicalBytes: 18 * gb).fits)
        XCTAssertTrue(ModelFit(model("gemma-4-26b-a4b"), physicalBytes: 24 * gb).fits)
        XCTAssertFalse(ModelFit(model("qwen3.6-35b-a3b"), physicalBytes: 16 * gb).fits)
        XCTAssertFalse(ModelFit(model("qwen3.6-35b-a3b"), physicalBytes: 24 * gb).fits)
        XCTAssertTrue(ModelFit(model("qwen3.6-35b-a3b"), physicalBytes: 32 * gb).fits)
        XCTAssertTrue(ModelFit(model("qwen3.6-35b-a3b"), physicalBytes: 36 * gb).fits)
        XCTAssertFalse(ModelFit(model("qwen3.5-122b-a10b"), physicalBytes: 64 * gb).fits)
        XCTAssertTrue(ModelFit(model("qwen3.5-122b-a10b"), physicalBytes: 96 * gb).fits)
    }

    func testEveryCatalogModelHasAModelThatFitsTheMinimumMac() {
        let catalog = CatalogStore.bundled()
        let minimum = UInt64(catalog.minMemoryGB) << 30
        let recommended = CatalogStore.recommendedModel(forMemoryGB: catalog.minMemoryGB, catalog: catalog)
        XCTAssertTrue(ModelFit(recommended, physicalBytes: minimum).fits)
    }

    /// `sysctl hw.memsize` on a 32 GB Mac: 34359738368 bytes (32 GiB).
    func testThirtyTwoGigabyteMacRunsQwen35B() {
        let fit = ModelFit(model("qwen3.6-35b-a3b"), physicalBytes: 34_359_738_368)
        XCTAssertTrue(fit.fits)
        XCTAssertEqual(fit.thisMacGB, 32)
        for model in CatalogStore.bundled().models where model.recommendedFor.contains(where: { $0 <= 32 }) {
            XCTAssertTrue(ModelFit(model, physicalBytes: 34_359_738_368).fits, model.id)
        }
    }

    func testMessage() {
        let fit = ModelFit(model("qwen3.6-35b-a3b"), physicalBytes: 16 * gb)
        XCTAssertEqual(fit.message, "Needs a Mac with 32 GB of memory. This Mac has 16 GB.")
    }

    func testCatalogOverride() {
        var m = model("qwen3.5-9b")
        m.minMemoryGB = 64
        XCTAssertFalse(ModelFit(m, physicalBytes: 48 * gb).fits)
        XCTAssertEqual(ModelFit(m, physicalBytes: 48 * gb).requiredGB, 64)
    }
}
