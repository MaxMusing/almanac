import XCTest

@testable import Almanac

/// The drive's manifest and every guard on what it may say: a drive is untrusted.
final class DriveManifestTests: XCTestCase {
    private let digest = String(repeating: "0a", count: 32)
    private let catalog = DriveFixture.makeCatalog()

    private func manifest(_ files: [DriveManifest.Entry], schema: Int = DriveManifest.currentSchema) -> DriveManifest {
        DriveManifest(
            schema: schema, appVersion: "1.0", appBuild: "1", minimumMacOS: "14.0", architecture: "arm64",
            created: Date(timeIntervalSince1970: 1_800_000_000),
            diskImage: .init(path: "Install Almanac.dmg", bytes: 10, sha256: digest), files: files)
    }

    private func entry(_ path: String, kind: DriveManifest.Kind = .library, item: String = "wikimed", sha: String? = nil, bytes: Int64 = 1)
        -> DriveManifest.Entry
    {
        DriveManifest.Entry(path: path, bytes: bytes, sha256: sha ?? digest, kind: kind, itemID: item)
    }

    private func json(_ manifest: DriveManifest) throws -> String {
        String(decoding: try DriveManifest.encode(manifest), as: UTF8.self)
    }

    // MARK: Decoding

    func testRoundTrip() throws {
        var library = entry("library/wikimed_en_all_nopic_2026-10.zim")
        library.source = .init(url: DriveFixture.zimSource, sha256: digest, bytes: 1)
        let original = manifest([library, entry("maps/map-world.pmtiles", kind: .map, item: "map-world")])
        XCTAssertEqual(try DriveManifest.decode(DriveManifest.encode(original)), original)
        // Kinds are written as words, the asset kind with a hyphen.
        XCTAssertTrue(try json(manifest([entry("x", kind: .mapAsset)])).contains(#""map-asset""#))
    }

    func testRefusesAnOversizedManifestWithoutReadingIt() {
        let data = Data(repeating: 0x20, count: DriveManifest.maxBytes + 1)
        XCTAssertThrowsError(try DriveManifest.decode(data)) { XCTAssertEqual($0 as? DriveManifestError, .tooLarge) }
    }

    func testRefusesTooManyFiles() throws {
        let files = (0...DriveManifest.maxEntries).map { entry("library/f\($0).zim") }
        let data = try DriveManifest.encode(manifest(files))
        XCTAssertLessThan(data.count, DriveManifest.maxBytes)
        XCTAssertThrowsError(try DriveManifest.decode(data)) { XCTAssertEqual($0 as? DriveManifestError, .tooManyFiles) }
    }

    func testRefusesANewerSchemaPlainly() throws {
        let data = try DriveManifest.encode(manifest([], schema: DriveManifest.currentSchema + 1))
        XCTAssertThrowsError(try DriveManifest.decode(data)) { error in
            XCTAssertEqual(error as? DriveManifestError, .newerSchema)
            XCTAssertTrue((error as? DriveManifestError)?.message.contains("newer version of Almanac") == true)
        }
        XCTAssertThrowsError(try DriveManifest.decode(DriveManifest.encode(manifest([], schema: 0))))
    }

    func testRefusesAnUnknownKind() throws {
        let text = try json(manifest([entry("library/a.zim")])).replacingOccurrences(of: #""library""#, with: #""script""#)
        XCTAssertThrowsError(try DriveManifest.decode(Data(text.utf8))) { XCTAssertEqual($0 as? DriveManifestError, .unknownKind("script")) }
    }

    func testRefusesMalformedJSONAndMissingFields() throws {
        XCTAssertThrowsError(try DriveManifest.decode(Data("not json".utf8))) { XCTAssertEqual($0 as? DriveManifestError, .unreadable) }
        let missing = try json(manifest([entry("library/a.zim")])).replacingOccurrences(of: #""sha256""#, with: #""other""#)
        XCTAssertThrowsError(try DriveManifest.decode(Data(missing.utf8))) { XCTAssertEqual($0 as? DriveManifestError, .unreadable) }
    }

    func testRefusesSizesOutOfRange() throws {
        for bytes in [Int64(-1), DriveManifest.maxFileBytes + 1] {
            let data = try DriveManifest.encode(manifest([entry("library/a.zim", bytes: bytes)]))
            XCTAssertThrowsError(try DriveManifest.decode(data)) { XCTAssertEqual($0 as? DriveManifestError, .badSize("library/a.zim")) }
        }
    }

    func testRefusesTheSamePathTwiceIgnoringCaseAndNormalization() throws {
        for (a, b) in [("library/A.zim", "library/a.zim"), ("maps/caf\u{E9}.pmtiles", "maps/cafe\u{301}.pmtiles")] {
            let data = try DriveManifest.encode(manifest([entry(a), entry(b)]))
            XCTAssertThrowsError(try DriveManifest.decode(data)) { XCTAssertEqual($0 as? DriveManifestError, .duplicatePath(b)) }
        }
    }

    // MARK: Paths

    func testOnlySafeRelativePathsPass() {
        let unsafe = [
            "", "/etc/passwd", "~/x", "../x", "library/../../x", "a//b", "a/./b", "a/", ".", "..", "a/\u{0}b", "a\\b", "a/\u{7}b", "a\nb",
            String(repeating: "a/", count: 600) + "b",
        ]
        for path in unsafe { XCTAssertNil(DrivePath.components(path), path) }
        XCTAssertEqual(DrivePath.components("library/x.zim"), ["library", "x.zim"])
        XCTAssertEqual(
            DrivePath.components("maps/assets/fonts/Noto Sans Regular/0-255.pbf"),
            ["maps", "assets", "fonts", "Noto Sans Regular", "0-255.pbf"])
    }

    func testDriveClutterIsRecognised() {
        for name in ["._x.zim", ".DS_Store", ".Spotlight-V100", ".fseventsd", ".Trashes", ".copy-state.json"] {
            XCTAssertTrue(DrivePath.isClutter(name), name)
        }
        XCTAssertFalse(DrivePath.isClutter("wikimed_en_all_nopic_2026-10.zim"))
    }

    // MARK: Layout

    private func target(_ entry: DriveManifest.Entry) -> Result<DriveLayout.Target, DriveLayout.Refusal> {
        DriveLayout.target(for: entry, catalog: catalog)
    }

    func testAModelFileGoesToTheCatalogsFolderForIt() throws {
        let file = catalog.models[0].files[1]
        let result = target(entry("models/tiny-model/sub/model.safetensors", kind: .model, item: "tiny-model", sha: file.sha256, bytes: file.bytes!))
        let target = try result.get()
        // The folder carries the pinned revision, which the manifest never names.
        XCTAssertEqual(target.destination, ["models", "tiny-model@abcdef123456", "sub", "model.safetensors"])
        XCTAssertEqual(target.pinnedSHA256, file.sha256)
    }

    func testModelGuards() {
        let file = catalog.models[0].files[0]
        let pin = file.sha256!
        let bytes = file.bytes!
        XCTAssertEqual(target(entry("models/nope/config.json", kind: .model, item: "nope", sha: pin, bytes: bytes)), .failure(.unknownItem))
        XCTAssertEqual(target(entry("models/big-model/config.json", kind: .model, item: "tiny-model", sha: pin, bytes: bytes)), .failure(.wrongPlace))
        XCTAssertEqual(target(entry("models/tiny-model/run.sh", kind: .model, item: "tiny-model", sha: pin, bytes: bytes)), .failure(.wrongPlace))
        XCTAssertEqual(target(entry("library/config.json", kind: .model, item: "tiny-model", sha: pin, bytes: bytes)), .failure(.wrongPlace))
        // The manifest agreeing with a file isn't enough: it must be the catalog's file.
        XCTAssertEqual(target(entry("models/tiny-model/config.json", kind: .model, item: "tiny-model", bytes: bytes)), .failure(.notTheCatalogFile))
        XCTAssertEqual(target(entry("models/tiny-model/config.json", kind: .model, item: "tiny-model", sha: pin, bytes: 1)), .failure(.notTheCatalogFile))
        XCTAssertEqual(target(entry("models/tiny-model/config.json", kind: .model, item: "tiny-model", sha: "zz")), .failure(.badHash))
    }

    func testLibraryGuards() throws {
        XCTAssertEqual(try target(entry("library/wikimed_en_all_nopic_2026-10.zim")).get().destination, ["library", "wikimed_en_all_nopic_2026-10.zim"])
        // An earlier edition of the item is still the item.
        XCTAssertNoThrow(try target(entry("library/wikimed_en_all_mini_2024-01.zim")).get())
        XCTAssertEqual(target(entry("library/../x.zim")), .failure(.unsafePath))
        XCTAssertEqual(target(entry("library/evil.app")), .failure(.wrongPlace))
        XCTAssertEqual(target(entry("library/sub/wikimed_en_all_nopic_2026-10.zim")), .failure(.wrongPlace))
        XCTAssertEqual(target(entry("library/ifixit_en_all_2026-10.zim")), .failure(.wrongPlace))
        XCTAssertEqual(target(entry("library/wikimed en.zim")), .failure(.wrongPlace))
        XCTAssertEqual(target(entry("models/wikimed_en_all_nopic_2026-10.zim")), .failure(.wrongPlace))
        XCTAssertEqual(target(entry("library/wikimed_en_all_nopic_2026-10.zim", item: "unknown")), .failure(.unknownItem))
        // A map's id isn't a Library item.
        XCTAssertEqual(target(entry("library/wikimed_en_all_nopic_2026-10.zim", item: "map-world")), .failure(.unknownItem))
    }

    func testMapAndAssetGuards() throws {
        let pack = DriveFixture.sha(DriveFixture.pack)
        let font = DriveFixture.sha(DriveFixture.font)
        XCTAssertEqual(try target(entry("maps/map-world.pmtiles", kind: .map, item: "map-world", sha: pack)).get().destination, ["maps", "map-world.pmtiles"])
        XCTAssertEqual(target(entry("maps/other.pmtiles", kind: .map, item: "map-world", sha: pack)), .failure(.wrongPlace))
        XCTAssertEqual(target(entry("maps/map-world.pmtiles", kind: .map, item: "map-world")), .failure(.notTheCatalogFile))
        XCTAssertEqual(target(entry("maps/wikimed.pmtiles", kind: .map, item: "wikimed", sha: pack)), .failure(.unknownItem))
        let asset = entry("maps/assets/fonts/Noto Sans Regular/0-255.pbf", kind: .mapAsset, item: DriveManifest.mapAssetsID, sha: font, bytes: 4)
        XCTAssertEqual(try target(asset).get().destination, ["maps", "assets", "fonts", "Noto Sans Regular", "0-255.pbf"])
        var elsewhere = asset
        elsewhere.path = "maps/assets/fonts/evil.pbf"
        XCTAssertEqual(target(elsewhere), .failure(.wrongPlace))
        var otherItem = asset
        otherItem.itemID = "map-world"
        XCTAssertEqual(target(otherItem), .failure(.unknownItem))
    }

    // MARK: Files on a drive

    func testFileCheckRefusesSymbolicLinksAnywhereOnTheWay() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("almanac-filecheck-\(UUID())", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("lib", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("library"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.zim"))
        try Data("ok".utf8).write(to: root.appendingPathComponent("library/ok.zim"))

        XCTAssertEqual(try DriveFileCheck.regularFile(at: ["library", "ok.zim"], under: root).bytes, 2)
        // A link as the file.
        try fm.createSymbolicLink(at: root.appendingPathComponent("library/link.zim"), withDestinationURL: outside.appendingPathComponent("secret.zim"))
        XCTAssertThrowsError(try DriveFileCheck.regularFile(at: ["library", "link.zim"], under: root)) {
            XCTAssertEqual($0 as? DriveFileCheck.Problem, .symbolicLink)
        }
        // A link as a folder on the way.
        try fm.createSymbolicLink(at: root.appendingPathComponent("maps"), withDestinationURL: outside)
        XCTAssertThrowsError(try DriveFileCheck.regularFile(at: ["maps", "secret.zim"], under: root)) {
            XCTAssertEqual($0 as? DriveFileCheck.Problem, .symbolicLink)
        }
        // The Library folder itself as a link.
        let linkedRoot = base.appendingPathComponent("linked", isDirectory: true)
        try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        XCTAssertThrowsError(try DriveFileCheck.regularFile(at: ["library", "ok.zim"], under: linkedRoot))
        // A folder where a file should be, and nothing at all.
        XCTAssertThrowsError(try DriveFileCheck.regularFile(at: ["library"], under: root)) { XCTAssertEqual($0 as? DriveFileCheck.Problem, .notAFile) }
        XCTAssertThrowsError(try DriveFileCheck.regularFile(at: ["library", "none.zim"], under: root)) {
            XCTAssertEqual($0 as? DriveFileCheck.Problem, .missing)
        }
    }
}
