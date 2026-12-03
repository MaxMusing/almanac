import XCTest

@testable import Almanac

/// Installing from an Almanac drive into a fresh data folder, end to end. The drive is made by
/// `DriveExporter` from the fixture's installed items, then treated as untrusted.
final class DriveImportTests: XCTestCase {
    private var fixture: DriveFixture!
    private let lots: Int64 = 1_000 * RecommendedLibrary.gigabyte

    override func setUp() async throws {
        fixture = try DriveFixture()
        try fixture.installEverything()
        try await fixture.makeDrive()
    }

    override func tearDown() async throws {
        fixture = nil
    }

    private func makeOffer(_ paths: DriveImportPaths, memory: UInt64 = DriveFixture.sixteenGB) throws -> DriveOffer {
        try DriveImportPlanner.offer(libraryFolder: fixture.libraryFolder, catalog: fixture.catalog, paths: paths, physicalBytes: memory)
    }

    private func install(_ items: [DriveItem], into paths: DriveImportPaths, registered: Box<[String]> = Box([])) async throws -> DriveImportResult {
        let importer = DriveImporter(paths: paths, catalog: fixture.catalog, libraryFolder: fixture.libraryFolder)
        return try await importer.run(items: items, progress: { _ in }, installed: { item in registered.value.append(item.id) })
    }

    func testInstallsEverythingLikeADownloadWould() async throws {
        let paths = try fixture.receiver()
        let offer = try makeOffer(paths)
        XCTAssertEqual(offer.items.map(\.id), ["tiny-model", "wikimed", "map-world"])
        XCTAssertEqual(offer.preferredModelID, "tiny-model")
        XCTAssertEqual(offer.ignoredFiles, 0)
        XCTAssertEqual(DriveImportPlanner.defaultSelection(offer, freeBytes: lots), ["tiny-model", "wikimed", "map-world"])

        let registered = Box<[String]>([])
        let result = try await install(offer.items, into: paths, registered: registered)
        XCTAssertEqual(result.installed, ["tiny-model", "wikimed", "map-world"])
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(registered.value, ["tiny-model", "wikimed", "map-world"])

        let model = paths.models.appendingPathComponent("tiny-model@abcdef123456")
        XCTAssertTrue(FileManager.default.fileExists(atPath: model.appendingPathComponent(".ready").path))
        XCTAssertEqual(try Data(contentsOf: model.appendingPathComponent("sub/model.safetensors")), DriveFixture.weights)
        XCTAssertTrue(fixture.model.missingFiles(in: model).isEmpty)
        XCTAssertEqual(try Data(contentsOf: paths.library.appendingPathComponent(DriveFixture.zimName)), DriveFixture.zim)
        XCTAssertEqual(try Data(contentsOf: paths.maps.appendingPathComponent("map-world.pmtiles")), DriveFixture.pack)
        XCTAssertEqual(try Data(contentsOf: paths.mapAssets.appendingPathComponent("fonts/Noto Sans Regular/0-255.pbf")), DriveFixture.font)
        // The Kiwix source and hash are remembered, as after a download.
        let source = LibrarySourceStore.load(library: paths.library)[DriveFixture.zimName]
        XCTAssertEqual(source?.url, DriveFixture.zimSource)
        XCTAssertEqual(source?.sha256, DriveFixture.sha(DriveFixture.zim))
        // Nothing is left staged.
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.staging.path))

        // Asked again, everything is already on this Mac.
        let again = try makeOffer(paths)
        XCTAssertTrue(again.items.allSatisfy(\.installed))
        XCTAssertTrue(DriveImportPlanner.defaultSelection(again, freeBytes: lots).isEmpty)
    }

    func testACorruptedFileIsRejectedAndNotInstalled() async throws {
        let zim = fixture.libraryFolder.appendingPathComponent("library/\(DriveFixture.zimName)")
        var damaged = DriveFixture.zim
        damaged[1_234] ^= 0x01
        try damaged.write(to: zim)
        let paths = try fixture.receiver()
        let result = try await install(try makeOffer(paths).items, into: paths)
        XCTAssertEqual(result.installed, ["tiny-model", "map-world"])
        XCTAssertEqual(result.failed.map(\.title), ["WikiMed"])
        XCTAssertTrue(result.failed[0].reason.contains("damaged"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.library.appendingPathComponent(DriveFixture.zimName).path))
        XCTAssertNil(LibrarySourceStore.load(library: paths.library)[DriveFixture.zimName])
    }

    func testACatalogPinOutranksTheManifest() async throws {
        // The drive swaps the model's weights and lists the new hash: the manifest agrees with the
        // file, but the catalog doesn't, so the model isn't offered at all.
        var bad = DriveFixture.weights
        bad[0] ^= 0xFF
        try bad.write(to: fixture.libraryFolder.appendingPathComponent("models/tiny-model/sub/model.safetensors"))
        var manifest = try fixture.readManifest()
        for i in manifest.files.indices where manifest.files[i].path.hasSuffix("model.safetensors") {
            manifest.files[i].sha256 = DriveFixture.sha(bad)
        }
        try fixture.writeManifest(manifest)
        let paths = try fixture.receiver()
        let offer = try makeOffer(paths)
        XCTAssertFalse(offer.items.contains { $0.id == "tiny-model" })
        XCTAssertGreaterThan(offer.ignoredFiles, 0)

        // And a file whose pin disagrees at copy time is refused there too.
        let clean = try fixture.receiver()
        var items = try self.makeOffer(clean).items
        items[0].files = items[0].files.map { file in
            var file = file
            file.expectedSHA256.append(String(repeating: "e", count: 64))
            return file
        }
        let result = try await install(items, into: clean)
        XCTAssertFalse(result.installed.contains("tiny-model"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: clean.models.appendingPathComponent("tiny-model@abcdef123456/.ready").path))
    }

    func testUnknownAndUnlistedFilesAreNeverCopied() async throws {
        var manifest = try fixture.readManifest()
        let lib = fixture.libraryFolder
        try Data("#!/bin/sh".utf8).write(to: lib.appendingPathComponent("library/run.sh"))
        try Data("x".utf8).write(to: lib.appendingPathComponent("library/._\(DriveFixture.zimName)"))
        try Data("x".utf8).write(to: lib.appendingPathComponent("library/unlisted_en_all_2026-10.zim"))
        manifest.files.append(.init(path: "library/run.sh", bytes: 9, sha256: DriveFixture.sha(Data("#!/bin/sh".utf8)), kind: .library, itemID: "wikimed"))
        manifest.files.append(.init(path: "../../escape.zim", bytes: 1, sha256: String(repeating: "a", count: 64), kind: .library, itemID: "wikimed"))
        manifest.files.append(
            .init(path: "models/stranger/config.json", bytes: 1, sha256: String(repeating: "a", count: 64), kind: .model, itemID: "stranger"))
        try fixture.writeManifest(manifest)

        let paths = try fixture.receiver()
        let offer = try makeOffer(paths)
        XCTAssertEqual(offer.ignoredFiles, 3)
        XCTAssertEqual(offer.items.map(\.id), ["tiny-model", "wikimed", "map-world"])
        _ = try await install(offer.items, into: paths)
        let installed = try FileManager.default.contentsOfDirectory(atPath: paths.library.path).filter { !$0.hasPrefix(".sources") }
        XCTAssertEqual(installed, [DriveFixture.zimName])
    }

    func testASymbolicLinkOnTheDriveIsRefused() throws {
        let zim = fixture.libraryFolder.appendingPathComponent("library/\(DriveFixture.zimName)")
        let elsewhere = fixture.base.appendingPathComponent("elsewhere.zim")
        try FileManager.default.moveItem(at: zim, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: zim, withDestinationURL: elsewhere)
        let offer = try makeOffer(try fixture.receiver())
        XCTAssertEqual(offer.items.map(\.id), ["tiny-model", "map-world"])
        XCTAssertEqual(offer.ignoredFiles, 1)
    }

    func testAFileOfTheWrongSizeIsRefused() throws {
        try (DriveFixture.zim + Data([0])).write(to: fixture.libraryFolder.appendingPathComponent("library/\(DriveFixture.zimName)"))
        let offer = try makeOffer(try fixture.receiver())
        XCTAssertFalse(offer.items.contains { $0.id == "wikimed" })
    }

    func testAManifestTooBigOrNewerIsRefusedPlainly() throws {
        let url = fixture.libraryFolder.appendingPathComponent("manifest.json")
        try Data(repeating: 0x20, count: DriveManifest.maxBytes + 1).write(to: url)
        XCTAssertThrowsError(try makeOffer(try fixture.receiver())) { XCTAssertEqual($0 as? DriveManifestError, .tooLarge) }
        var manifest = DriveManifest(
            schema: DriveManifest.currentSchema + 1, appVersion: "99", appBuild: "1", minimumMacOS: "14.0", architecture: "arm64", created: Date(),
            diskImage: nil, files: [])
        try fixture.writeManifest(manifest)
        XCTAssertThrowsError(try makeOffer(try fixture.receiver())) { XCTAssertEqual($0 as? DriveManifestError, .newerSchema) }
        manifest.schema = DriveManifest.currentSchema
        try fixture.writeManifest(manifest)
        XCTAssertNoThrow(try makeOffer(try fixture.receiver()))
    }

    func testAModelTooBigForThisMacIsShownButNotChosen() throws {
        let offer = try makeOffer(try fixture.receiver(), memory: 1 << 20)
        let model = try XCTUnwrap(offer.items.first { $0.id == "tiny-model" })
        XCTAssertNotNil(model.unavailable)
        XCTAssertFalse(model.selectable)
        XCTAssertNil(offer.preferredModelID)
        XCTAssertFalse(DriveImportPlanner.defaultSelection(offer, freeBytes: lots).contains("tiny-model"))
    }

    func testDefaultsToWhatFitsAndRefusesToFillTheDisk() throws {
        let offer = try makeOffer(try fixture.receiver())
        // With almost no room past the 50 GB the recommended Library keeps free, only the model is picked.
        let tight = RecommendedLibrary.keepFree + 4_000
        XCTAssertEqual(DriveImportPlanner.defaultSelection(offer, freeBytes: tight), ["tiny-model"])
        let all = offer.items
        XCTAssertTrue(DriveImportPlanner.space(for: all, freeBytes: lots).fits)
        XCTAssertFalse(DriveImportPlanner.space(for: all, freeBytes: DriveImportPlanner.keepFree).fits)
    }

    func testAnEarlierEditionOrAnyEditionOfTheSameFileCountsAsInstalled() throws {
        let paths = try fixture.receiver()
        try FileManager.default.createDirectory(at: paths.library, withIntermediateDirectories: true)
        try Data("older".utf8).write(to: paths.library.appendingPathComponent("wikimed_en_all_nopic_2024-01.zim"))
        let offer = try makeOffer(paths)
        XCTAssertEqual(offer.items.first { $0.id == "wikimed" }?.installed, true)
    }

    func testResumesAStagedPartialCopy() async throws {
        let paths = try fixture.receiver()
        let staged = paths.staging.appendingPathComponent("library/\(DriveFixture.zimName).partial")
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        try DriveFixture.zim.prefix(2_000).write(to: staged)
        let checked = Box(false)
        let items = try makeOffer(paths).items.filter { $0.id == "wikimed" }
        let importer = DriveImporter(paths: paths, catalog: fixture.catalog, libraryFolder: fixture.libraryFolder)
        let result = try await importer.run(
            items: items,
            progress: { progress in if progress.phase == .checking { checked.value = true } },
            installed: { _ in })
        XCTAssertEqual(result.installed, ["wikimed"])
        XCTAssertTrue(checked.value)
        XCTAssertEqual(try Data(contentsOf: paths.library.appendingPathComponent(DriveFixture.zimName)), DriveFixture.zim)
    }

    // MARK: Onboarding

    func testOnboardingFromADriveQueuesNoDownloads() {
        let catalog = fixture.catalog
        let finish = DriveOnboarding.finish(catalog: catalog, physicalBytes: DriveFixture.sixteenGB, installedModelIDs: ["tiny-model"])
        XCTAssertEqual(finish, DriveOnboarding.Finish(modelID: "tiny-model", downloads: []))
        // A model that doesn't fit is never chosen; with none, onboarding stays open to pick one.
        XCTAssertEqual(DriveOnboarding.finish(catalog: catalog, physicalBytes: DriveFixture.sixteenGB, installedModelIDs: ["big-model"]).modelID, nil)
        XCTAssertEqual(DriveOnboarding.finish(catalog: catalog, physicalBytes: DriveFixture.sixteenGB, installedModelIDs: []).downloads, [])
    }

    func testOnboardingPrefersTheRecommendedModelThenTheLargestThatFits() {
        var catalog = fixture.catalog
        var mid = catalog.models[0]
        mid.id = "mid-model"
        mid.recommendedFor = []
        mid.bytes = 9_000_000_000
        var small = catalog.models[0]
        small.id = "small-model"
        small.recommendedFor = []
        small.bytes = 1_000_000_000
        catalog.models += [mid, small]
        let memory = DriveFixture.sixteenGB
        XCTAssertEqual(
            DriveOnboarding.preferredModel(catalog: catalog, physicalBytes: memory, among: ["tiny-model", "mid-model", "small-model"])?.id, "tiny-model")
        XCTAssertEqual(DriveOnboarding.preferredModel(catalog: catalog, physicalBytes: memory, among: ["mid-model", "small-model"])?.id, "mid-model")
    }
}
