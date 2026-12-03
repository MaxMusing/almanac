import XCTest

@testable import Almanac

/// Making an Almanac drive, end to end, into a temporary folder standing in for the drive.
final class DriveExportTests: XCTestCase {
    private var fixture: DriveFixture!

    override func setUpWithError() throws {
        fixture = try DriveFixture()
        try fixture.installEverything()
    }

    override func tearDownWithError() throws {
        fixture = nil
    }

    func testInventoryListsWhatsInstalledAndNothingElse() throws {
        let fm = FileManager.default
        // Things that must never go on a drive.
        try Data("x".utf8).write(to: fixture.root.appendingPathComponent("library/my_own_file.zim"))
        try Data("x".utf8).write(to: fixture.root.appendingPathComponent("library/ifixit_en_all_2026-10.zim.partial"))
        try fm.createDirectory(at: fixture.root.appendingPathComponent("my-files"), withIntermediateDirectories: true)
        try Data("private".utf8).write(to: fixture.root.appendingPathComponent("my-files/notes.pdf"))
        try fm.createDirectory(at: fixture.root.appendingPathComponent("data"), withIntermediateDirectories: true)
        try Data("chats".utf8).write(to: fixture.root.appendingPathComponent("data/threads.sqlite"))
        // A model folder without .ready is still downloading.
        try fm.createDirectory(at: fixture.root.appendingPathComponent("models/big-model@abcdef123456"), withIntermediateDirectories: true)

        let items = DriveInventory.installed(catalog: fixture.catalog, root: fixture.root)
        XCTAssertEqual(items.map(\.id), ["tiny-model", "wikimed", "map-world"])
        XCTAssertEqual(items.map(\.group), [.models, .library, .maps])
        let paths = items.flatMap(\.files).map(\.drivePath)
        XCTAssertEqual(
            paths,
            [
                "models/tiny-model/config.json", "models/tiny-model/sub/model.safetensors", "library/\(DriveFixture.zimName)",
                "maps/map-world.pmtiles", "maps/assets/fonts/Noto Sans Regular/0-255.pbf",
            ])
        XCTAssertEqual(items[1].files[0].librarySource?.url, DriveFixture.zimSource)
        XCTAssertEqual(items[1].title, "WikiMed")
    }

    func testMakesACompleteDrive() async throws {
        let result = try await fixture.makeDrive()
        XCTAssertTrue(result.isComplete)
        XCTAssertNil(result.diskImageProblem)
        XCTAssertEqual(result.copiedFiles, 5)

        let lib = fixture.libraryFolder
        XCTAssertEqual(try Data(contentsOf: lib.appendingPathComponent("models/tiny-model/sub/model.safetensors")), DriveFixture.weights)
        XCTAssertEqual(try Data(contentsOf: lib.appendingPathComponent("library/\(DriveFixture.zimName)")), DriveFixture.zim)
        XCTAssertEqual(try Data(contentsOf: lib.appendingPathComponent("maps/map-world.pmtiles")), DriveFixture.pack)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lib.appendingPathComponent(".copy-state.json").path))

        let manifest = try fixture.readManifest()
        XCTAssertEqual(manifest.schema, DriveManifest.currentSchema)
        XCTAssertEqual(manifest.appVersion, "9.9.9")
        XCTAssertEqual(manifest.minimumMacOS, "14.0")
        XCTAssertEqual(manifest.architecture, "arm64")
        XCTAssertEqual(manifest.files.count, 5)
        let zim = try XCTUnwrap(manifest.files.first { $0.kind == .library })
        XCTAssertEqual(zim.sha256, DriveFixture.sha(DriveFixture.zim))
        XCTAssertEqual(zim.bytes, Int64(DriveFixture.zim.count))
        XCTAssertEqual(zim.itemID, "wikimed")
        XCTAssertEqual(zim.source?.url, DriveFixture.zimSource)
        XCTAssertEqual(zim.source?.sha256, zim.sha256)

        // A fresh image of the running app, never a shell: ditto without the quarantine flag, then hdiutil.
        let calls = fixture.runner.calls
        XCTAssertEqual(calls.map(\.0), [DriveDiskImage.ditto, DriveDiskImage.hdiutil])
        XCTAssertEqual(calls[0].1.first, "--noqtn")
        XCTAssertEqual(calls[0].1[1], fixture.app.path)
        XCTAssertEqual(Array(calls[1].1.prefix(3)), ["create", "-volname", "Almanac"])
        let image = fixture.drive.appendingPathComponent("Almanac Drive/Install Almanac.dmg")
        XCTAssertEqual(try Data(contentsOf: image), Data("disk image".utf8))
        XCTAssertEqual(manifest.diskImage?.sha256, DriveFixture.sha(Data("disk image".utf8)))
        XCTAssertEqual(result.diskImageSHA256, manifest.diskImage?.sha256)
        // The image is made outside the drive and the work folder goes afterwards.
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.base.appendingPathComponent("work").path))

        let readMe = try String(contentsOf: fixture.drive.appendingPathComponent("Almanac Drive/READ ME.txt"), encoding: .utf8)
        XCTAssertTrue(readMe.contains(manifest.diskImage!.sha256))
        XCTAssertTrue(readMe.contains("macOS 14"))
        XCTAssertTrue(readMe.contains("16 GB"))
        XCTAssertTrue(readMe.contains("Install from this drive"))
        XCTAssertTrue(readMe.contains("exFAT"))
        XCTAssertTrue(readMe.contains("no internet"))

        // The drive is found where an installing Mac looks.
        XCTAssertEqual(DriveLocator.libraryFolder(in: fixture.drive)?.standardizedFileURL, lib.standardizedFileURL)
    }

    func testAFailedDiskImageIsReportedButTheLibraryIsKept() async throws {
        fixture.runner.failImage = true
        let result = try await fixture.makeDrive()
        XCTAssertFalse(result.isComplete)
        XCTAssertNotNil(result.diskImageProblem)
        let manifest = try fixture.readManifest()
        XCTAssertNil(manifest.diskImage)
        XCTAssertEqual(manifest.files.count, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.drive.appendingPathComponent("Almanac Drive/Install Almanac.dmg").path))

        // Running it again adds the image and copies nothing else.
        fixture.runner.failImage = false
        let again = try await fixture.makeDrive()
        XCTAssertTrue(again.isComplete)
        XCTAssertEqual(again.copiedFiles, 0)
        XCTAssertEqual(again.skippedFiles, 5)
    }

    func testRunningAgainSkipsWhatsThereAndRemovesWhatWasntChosen() async throws {
        try await fixture.makeDrive()
        let items = DriveInventory.installed(catalog: fixture.catalog, root: fixture.root).filter { $0.id != "map-world" }
        let result = try await fixture.exporter().run(items: items) { _ in }
        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertEqual(result.skippedFiles, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.libraryFolder.appendingPathComponent("maps/map-world.pmtiles").path))
        XCTAssertEqual(try fixture.readManifest().files.map(\.kind), [.library, .model, .model])
        // The installer from the first run is reused.
        XCTAssertEqual(fixture.runner.calls.count, 2)
    }

    func testACancelledCopyLeavesNoManifestAndResumes() async throws {
        let items = DriveInventory.installed(catalog: fixture.catalog, root: fixture.root)
        let exporter = fixture.exporter()
        let box = TaskBox()
        let outcome = Box<Error?>(nil)
        let task = Task {
            do {
                _ = try await exporter.run(items: items) { progress in
                    if progress.item == "WikiMed" { box.cancel() }
                }
            } catch {
                outcome.value = error
            }
        }
        box.set(task)
        await task.value
        XCTAssertTrue(outcome.value is CancellationError, String(describing: outcome.value))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.libraryFolder.appendingPathComponent("manifest.json").path))
        XCTAssertNil(DriveLocator.libraryFolder(in: fixture.drive), "a drive being made is never offered")
        let state = try XCTUnwrap(DriveCopyState.load(fixture.libraryFolder.appendingPathComponent(".copy-state.json")))
        XCTAssertTrue(state.files.contains { $0.kind == .model })

        let result = try await fixture.exporter().run(items: items) { _ in }
        XCTAssertTrue(result.isComplete)
        XCTAssertGreaterThanOrEqual(result.skippedFiles, 2)
        XCTAssertEqual(try fixture.readManifest().files.count, 5)
    }

    func testAFileOnThisMacThatFailsItsPinIsNotCopied() async throws {
        let weights = fixture.root.appendingPathComponent("models/tiny-model@abcdef123456/sub/model.safetensors")
        var damaged = DriveFixture.weights
        damaged[10] ^= 0xFF
        try damaged.write(to: weights)
        do {
            try await fixture.makeDrive()
            XCTFail("copied a damaged model")
        } catch {
            XCTAssertEqual(error as? DriveExportError, .damagedOnMac("Tiny Model"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.libraryFolder.appendingPathComponent("models/tiny-model/sub/model.safetensors").path))
    }

    // MARK: Space

    func testSpaceCountsWhatsAlreadyOnTheDrive() {
        let file = { (path: String, bytes: Int64) in
            DriveFile(drivePath: path, source: URL(fileURLWithPath: "/x"), bytes: bytes, kind: .library, itemID: "wikimed")
        }
        let files = [file("library/a.zim", 1_000), file("library/b.zim", 2_000), file("library/c.zim", 3_000)]
        var existing = DriveExisting()
        existing.complete["library/a.zim"] = DriveManifest.Entry(path: "library/a.zim", bytes: 1_000, sha256: "", kind: .library, itemID: "wikimed")
        existing.complete["library/old.zim"] = DriveManifest.Entry(path: "library/old.zim", bytes: 500, sha256: "", kind: .library, itemID: "wikimed")
        existing.partialBytes["library/b.zim"] = 1_500
        let space = DriveSpace.forExport(files: files, onDrive: existing, freeBytes: 10_000, diskImageBytes: 100)
        XCTAssertEqual(space.needed, 500 + 3_000 + 100)
        XCTAssertEqual(space.free, 10_500)
        XCTAssertFalse(space.fits, "the headroom is kept")
        XCTAssertTrue(DriveSpace.forExport(files: files, onDrive: existing, freeBytes: 1_000_000_000, diskImageBytes: 100).fits)
        XCTAssertEqual(DriveSpace(needed: 12_300_000_000, free: 40_000_000_000).sentence(place: "The drive"), "Needs 12.3 GB. The drive has 40.0 GB free.")
    }
}
