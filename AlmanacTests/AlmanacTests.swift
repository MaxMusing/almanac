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
        XCTAssertEqual(m.id, "qwen3.6-35b-a3b")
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

    private func permissions(_ url: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber).map { $0.intValue & 0o777 }
    }

    func testDataFoldersAreOwnerOnly() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let file = dir.appendingPathComponent("threads.sqlite")
        try Data("x".utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        XCTAssertTrue(AppPaths.restrictToOwner(dir))
        XCTAssertEqual(permissions(dir), 0o700)
        // Files inside are left as they are.
        XCTAssertEqual(permissions(file), 0o644)
        // A folder that isn't there is no error.
        XCTAssertFalse(AppPaths.restrictToOwner(dir.appendingPathComponent("missing")))

        XCTAssertEqual(permissions(AppPaths.root), 0o700)
        XCTAssertEqual(permissions(AppPaths.data), 0o700)
    }

    func testDatabaseDefaultThread() throws {
        // Uses app support DB — just ensure type works via shared if available
        let db = Database.shared
        let thread = try db.ensureDefaultThread()
        XCTAssertEqual(thread.title, "Chat")
        XCTAssertTrue(thread.isPinned)
    }
}
