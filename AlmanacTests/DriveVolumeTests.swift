import AppKit
import XCTest

@testable import Almanac

/// Which drives Almanac copies to, and how it finds Almanac drives. Volumes are faked: tests
/// never look at real drives.
@MainActor
final class DriveVolumeTests: XCTestCase {
    private func volume(_ type: String, at path: String = "/Volumes/Stick", readOnly: Bool = false, root: Bool = false) -> DriveVolume {
        DriveVolume(
            mountPoint: URL(fileURLWithPath: path, isDirectory: true), name: "Stick", fileSystem: DriveFileSystem(typeName: type),
            freeBytes: 1_000_000_000, isReadOnly: readOnly, isRootFileSystem: root)
    }

    private let data = DriveVolume(
        mountPoint: URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true), name: "Data", fileSystem: .apfs, freeBytes: 0,
        isReadOnly: false, isRootFileSystem: false)

    func testFileSystemNames() {
        XCTAssertEqual(DriveFileSystem(typeName: "apfs"), .apfs)
        XCTAssertEqual(DriveFileSystem(typeName: "HFS"), .hfs)
        XCTAssertEqual(DriveFileSystem(typeName: "exfat"), .exfat)
        XCTAssertEqual(DriveFileSystem(typeName: "msdos"), .fat32)
        XCTAssertEqual(DriveFileSystem(typeName: "ntfs"), .other("ntfs"))
        XCTAssertEqual(DriveFileSystem.fat32.name, "FAT32")
    }

    func testCopiesToAPFSHFSAndExFATDrives() {
        for type in ["apfs", "hfs", "exfat"] {
            XCTAssertNil(DriveTarget.problem(with: volume(type), dataVolume: data), type)
        }
    }

    func testRefusesFAT32WithAPlainReason() {
        let problem = DriveTarget.problem(with: volume("msdos"), dataVolume: data)
        XCTAssertEqual(problem, .fat32)
        XCTAssertTrue(problem?.message.contains("4 GB") == true)
        XCTAssertTrue(problem?.message.contains("exFAT") == true)
    }

    func testRefusesUnknownFormats() {
        for type in ["ntfs", "smbfs", "webdav", ""] {
            guard case .unsupported = DriveTarget.problem(with: volume(type), dataVolume: data) else {
                return XCTFail("\(type) wasn't refused")
            }
        }
    }

    func testRefusesThisMacsOwnDisks() {
        XCTAssertEqual(DriveTarget.problem(with: volume("apfs", at: "/", root: true), dataVolume: data), .thisMac)
        XCTAssertEqual(DriveTarget.problem(with: volume("apfs", at: "/System/Volumes/Data"), dataVolume: data), .thisMac)
        XCTAssertEqual(DriveTarget.problem(with: volume("exfat", readOnly: true), dataVolume: data), .readOnly)
        // A second volume on an internal disk is fine.
        XCTAssertNil(DriveTarget.problem(with: volume("apfs", at: "/Volumes/Spare"), dataVolume: data))
    }

    func testOnlyTopLevelVolumesCount() {
        XCTAssertTrue(DriveLocator.isTopLevelVolume(URL(fileURLWithPath: "/Volumes/Stick")))
        XCTAssertFalse(DriveLocator.isTopLevelVolume(URL(fileURLWithPath: "/Volumes/Stick/folder")))
        XCTAssertFalse(DriveLocator.isTopLevelVolume(URL(fileURLWithPath: "/")))
        XCTAssertFalse(DriveLocator.isTopLevelVolume(URL(fileURLWithPath: "/Users/me")))
    }

    // MARK: Finding drives

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-volume-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeLibrary(_ parts: [String], in folder: URL) throws -> URL {
        let library = parts.reduce(folder) { $0.appendingPathComponent($1, isDirectory: true) }
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: library.appendingPathComponent("manifest.json"))
        return library
    }

    func testFindsALibraryInEitherOfTwoPlacesOnly() throws {
        let a = try folder()
        let library = try makeLibrary(["Almanac Drive", "Almanac Library"], in: a)
        XCTAssertEqual(DriveLocator.libraryFolder(in: a)?.standardizedFileURL, library.standardizedFileURL)
        // Choosing the Almanac Drive folder itself works too.
        XCTAssertEqual(DriveLocator.libraryFolder(in: a.appendingPathComponent("Almanac Drive"))?.standardizedFileURL, library.standardizedFileURL)

        let b = try folder()
        let flat = try makeLibrary(["Almanac Library"], in: b)
        XCTAssertEqual(DriveLocator.libraryFolder(in: b)?.standardizedFileURL, flat.standardizedFileURL)

        // Deeper isn't looked at, and a drive still being made (no manifest) isn't offered.
        let c = try folder()
        _ = try makeLibrary(["Backups", "Almanac Library"], in: c)
        XCTAssertNil(DriveLocator.libraryFolder(in: c))
        let d = try folder()
        try FileManager.default.createDirectory(at: d.appendingPathComponent("Almanac Library"), withIntermediateDirectories: true)
        XCTAssertNil(DriveLocator.libraryFolder(in: d))
    }

    func testALinkedLibraryFolderIsNotADrive() throws {
        let real = try folder()
        let library = try makeLibrary(["Almanac Library"], in: real)
        let drive = try folder()
        try FileManager.default.createSymbolicLink(at: drive.appendingPathComponent("Almanac Library"), withDestinationURL: library)
        XCTAssertNil(DriveLocator.libraryFolder(in: drive))
    }

    func testWatcherNoticesDrivesComingAndGoing() async throws {
        let mount = try folder()
        let volumes = FakeVolumes()
        let center = NotificationCenter()
        let watcher = DriveWatcher(volumes: volumes, center: center)
        watcher.start()
        await watcher.settle()
        XCTAssertTrue(watcher.found.isEmpty)

        let library = try makeLibrary(["Almanac Drive", "Almanac Library"], in: mount)
        volumes.mounted = [DriveVolume(mountPoint: mount, name: "Stick", fileSystem: .exfat, freeBytes: 0, isReadOnly: false, isRootFileSystem: false)]
        center.post(name: NSWorkspace.didMountNotification, object: nil)
        try await waitUntil { watcher.found.count == 1 }
        XCTAssertEqual(watcher.found.first?.name, "Stick")
        XCTAssertEqual(watcher.found.first?.libraryFolder.standardizedFileURL, library.standardizedFileURL)

        volumes.mounted = []
        center.post(name: NSWorkspace.didUnmountNotification, object: nil)
        try await waitUntil { watcher.found.isEmpty }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out")
    }
}

final class FakeVolumes: DriveVolumeInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var _mounted: [DriveVolume] = []
    var mounted: [DriveVolume] {
        get { lock.withLock { _mounted } }
        set { lock.withLock { _mounted = newValue } }
    }

    func volume(containing url: URL) throws -> DriveVolume {
        let path = url.standardizedFileURL.path
        if let found = mounted.first(where: { path.hasPrefix($0.mountPoint.standardizedFileURL.path) }) { return found }
        return DriveVolume(
            mountPoint: URL(fileURLWithPath: "/"), name: "Macintosh HD", fileSystem: .apfs, freeBytes: 0, isReadOnly: false,
            isRootFileSystem: true)
    }

    func mountedVolumes() -> [DriveVolume] { mounted }
}
