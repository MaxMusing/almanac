import CryptoKit
import Foundation
import XCTest

@testable import Almanac

/// A small catalog, a data folder with one of everything installed, a folder standing in for a
/// drive and a fake `hdiutil`, all in a temporary folder. Never a real drive or the real data folder.
final class DriveFixture {
    let base: URL
    let root: URL
    let drive: URL
    let app: URL
    let catalog: Catalog
    let runner = FakeProcessRunner()

    static let config = Data(#"{"model_type": "tiny"}"#.utf8)
    static let weights = Data((0..<3_000).map { UInt8($0 % 251) })
    static let zimName = "wikimed_en_all_nopic_2026-10.zim"
    static let zim = Data((0..<5_000).map { UInt8(($0 * 7) % 256) })
    static let pack = Data((0..<2_000).map { UInt8(($0 * 3) % 256) })
    static let font = Data("font".utf8)
    static let zimSource = URL(string: "https://download.kiwix.org/zim/other/\(zimName)")!

    init() throws {
        let fm = FileManager.default
        base = fm.temporaryDirectory.appendingPathComponent("almanac-drive-\(UUID())", isDirectory: true)
        root = base.appendingPathComponent("root", isDirectory: true)
        drive = base.appendingPathComponent("drive", isDirectory: true)
        app = base.appendingPathComponent("Almanac.app", isDirectory: true)
        for dir in [root, drive, app.appendingPathComponent("Contents", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("plist".utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        catalog = Self.makeCatalog()
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func makeCatalog() -> Catalog {
        let model = CatalogModel(
            id: "tiny-model", name: "Tiny Model", engine: "mlx", recommendedFor: [16], bytes: Int64(config.count + weights.count),
            hf: .init(repo: "test/tiny", revision: "abcdef1234567890"),
            files: [
                CatalogFile(path: "config.json", sha256: sha(config), bytes: Int64(config.count)),
                CatalogFile(path: "sub/model.safetensors", sha256: sha(weights), bytes: Int64(weights.count)),
            ])
        var big = model
        big.id = "big-model"
        big.name = "Big Model"
        big.recommendedFor = [128]
        big.bytes = 100_000_000_000
        let wikimed = CatalogLibraryItem(
            id: "wikimed", name: "WikiMed", required: false, source: "kiwix", kiwixName: "wikimed_en_all", flavour: "nopic",
            bytes: Int64(zim.count), description: "Medical reference",
            earlier: [CatalogZimVariant(kiwixName: "wikimed_en_all", flavour: "mini", bytes: 10)],
            recommended: CatalogRecommendation(tier: .always, order: 20))
        let other = CatalogLibraryItem(
            id: "ifixit", name: "iFixit", required: false, source: "kiwix", kiwixName: "ifixit_en_all", flavour: "", bytes: 10,
            description: "Repair guides")
        let world = CatalogLibraryItem(
            id: "map-world", name: "World map", required: false, source: "pmtiles", bytes: Int64(pack.count),
            description: "Countries", map: CatalogMapPack(url: "https://example.com/map-world.pmtiles", sha256: sha(pack), overview: true),
            recommended: CatalogRecommendation(tier: .always, order: 30))
        let assets = CatalogMapAssets(
            base: "https://example.com/", files: [CatalogFile(path: "fonts/Noto Sans Regular/0-255.pbf", sha256: sha(font), bytes: 4)])
        return Catalog(version: 1, minMemoryGB: 16, models: [model, big], library: [wikimed, other, world], mapAssets: assets)
    }

    var model: CatalogModel { catalog.models[0] }

    /// Installs the model, WikiMed (with its Kiwix source), the world map and its font in `root`.
    func installEverything() throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("models/tiny-model@abcdef123456", isDirectory: true)
        try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Self.config.write(to: dir.appendingPathComponent("config.json"))
        try Self.weights.write(to: dir.appendingPathComponent("sub/model.safetensors"))
        try Data().write(to: dir.appendingPathComponent(".ready"))
        let library = root.appendingPathComponent("library", isDirectory: true)
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        try Self.zim.write(to: library.appendingPathComponent(Self.zimName))
        LibrarySourceStore.remember(
            LibrarySource(url: Self.zimSource, sha256: Self.sha(Self.zim), bytes: Int64(Self.zim.count)), forFile: Self.zimName,
            library: library)
        let fonts = root.appendingPathComponent("maps/assets/fonts/Noto Sans Regular", isDirectory: true)
        try fm.createDirectory(at: fonts, withIntermediateDirectories: true)
        try Self.pack.write(to: root.appendingPathComponent("maps/map-world.pmtiles"))
        try Self.font.write(to: fonts.appendingPathComponent("0-255.pbf"))
    }

    func exporter() -> DriveExporter {
        DriveExporter(
            target: drive, appBundle: app, appVersion: "9.9.9", appBuild: "99", diskImage: DriveDiskImage(runner: runner),
            workFolder: base.appendingPathComponent("work", isDirectory: true), now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    var libraryFolder: URL { drive.appendingPathComponent("Almanac Drive/Almanac Library", isDirectory: true) }

    /// Makes a drive from everything installed.
    @discardableResult
    func makeDrive() async throws -> DriveExportResult {
        let items = DriveInventory.installed(catalog: catalog, root: root)
        return try await exporter().run(items: items) { _ in }
    }

    func readManifest() throws -> DriveManifest {
        try DriveManifest.decode(Data(contentsOf: libraryFolder.appendingPathComponent("manifest.json")))
    }

    func writeManifest(_ manifest: DriveManifest) throws {
        try DriveManifest.encode(manifest).write(to: libraryFolder.appendingPathComponent("manifest.json"))
    }

    /// A fresh data folder for the Mac that installs from the drive.
    func receiver() throws -> DriveImportPaths {
        let other = base.appendingPathComponent("receiver-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        return DriveImportPaths(root: other)
    }

    static let sixteenGB: UInt64 = 16 << 30
}

/// Stands in for `ditto` and `hdiutil`: copies a folder and writes a small file as the image.
final class FakeProcessRunner: DriveProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(URL, [String])] = []
    private var _failImage = false

    var calls: [(URL, [String])] { lock.withLock { _calls } }
    var failImage: Bool {
        get { lock.withLock { _failImage } }
        set { lock.withLock { _failImage = newValue } }
    }

    func run(_ executable: URL, arguments: [String]) async throws -> DriveProcessOutput {
        let fail = lock.withLock {
            _calls.append((executable, arguments))
            return _failImage
        }
        let fm = FileManager.default
        if executable == DriveDiskImage.ditto, arguments.count == 3 {
            try fm.copyItem(at: URL(fileURLWithPath: arguments[1]), to: URL(fileURLWithPath: arguments[2]))
            return DriveProcessOutput(status: 0, output: "")
        }
        if executable == DriveDiskImage.hdiutil, let out = arguments.last {
            if fail { return DriveProcessOutput(status: 1, output: "hdiutil: create failed - Resource busy") }
            try Data("disk image".utf8).write(to: URL(fileURLWithPath: out))
            return DriveProcessOutput(status: 0, output: "created: \(out)")
        }
        return DriveProcessOutput(status: 127, output: "unexpected")
    }
}

/// Holds a task so a progress callback can cancel the copy it reports on.
final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    func set(_ task: Task<Void, Never>) { lock.withLock { self.task = task } }
    func cancel() { lock.withLock { task?.cancel() } }
}
