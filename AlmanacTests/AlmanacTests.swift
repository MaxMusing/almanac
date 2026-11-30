import XCTest

@testable import Almanac

final class AlmanacTests: XCTestCase {
    func testCatalogBundled() throws {
        let cat = CatalogStore.bundled()
        XCTAssertGreaterThanOrEqual(cat.minMemoryGB, 16)
        XCTAssertFalse(cat.models.isEmpty)
        XCTAssertTrue(cat.library.contains(where: { $0.id == "wikipedia" }))
    }

    func testRecommendedModelFor16() {
        let cat = CatalogStore.bundled()
        let m = CatalogStore.recommendedModel(forMemoryGB: 16, catalog: cat)
        XCTAssertEqual(m.id, "qwen3.5-9b")
    }

    func testRecommendedModelFor32() {
        let cat = CatalogStore.bundled()
        let m = CatalogStore.recommendedModel(forMemoryGB: 32, catalog: cat)
        XCTAssertTrue(["qwen3.6-35b-a3b", "gemma-4-26b-a4b", "qwen3.5-9b"].contains(m.id))
    }

    func testZimFixtureOpensAndSearches() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixture = root.appendingPathComponent("fixtures/wikipedia_en_ray-charles_mini.zim")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: fixture.path), "fixture missing")

        do {
            try AlmanacZimLibrary.shared().openPath(fixture.path, archiveID: "ray")
        } catch {
            XCTFail("open failed: \(error)")
            return
        }
        let archive = AlmanacZimLibrary.shared().archive(withID: "ray")
        XCTAssertNotNil(archive)
        let hits = archive?.search("Ray Charles", limit: 5) ?? []
        XCTAssertFalse(hits.isEmpty, "expected search hits for Ray Charles")
    }

    func testDatabaseDefaultThread() throws {
        // Uses app support DB — just ensure type works via shared if available
        let db = Database.shared
        let thread = try db.ensureDefaultThread()
        XCTAssertEqual(thread.title, "Chat")
        XCTAssertTrue(thread.isPinned)
    }
}
