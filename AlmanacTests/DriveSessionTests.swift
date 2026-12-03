import XCTest

@testable import Almanac

/// What the drive sheets do, with faked volumes and a fake `hdiutil`, in temporary folders.
@MainActor
final class DriveSessionTests: XCTestCase {
    private var fixture: DriveFixture!
    private let volumes = FakeVolumes()

    override func setUpWithError() throws {
        fixture = try DriveFixture()
        try fixture.installEverything()
    }

    override func tearDownWithError() throws {
        fixture = nil
    }

    private func stick(_ fileSystem: DriveFileSystem) -> DriveVolume {
        DriveVolume(
            mountPoint: fixture.drive, name: "Stick", fileSystem: fileSystem, freeBytes: 1_000 * RecommendedLibrary.gigabyte, isReadOnly: false,
            isRootFileSystem: false)
    }

    private func copySession() -> DriveCopySession {
        DriveCopySession(catalog: fixture.catalog, root: fixture.root, volumes: volumes, appBundle: fixture.app, runner: fixture.runner)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out")
    }

    func testCopyRefusesFAT32AndThisMacsOwnDisk() {
        volumes.mounted = [stick(.fat32)]
        let session = copySession()
        XCTAssertEqual(session.drives.first?.problem, .fat32)
        session.use(folder: fixture.drive)
        XCTAssertEqual(session.driveProblem, DriveTargetProblem.fat32.message)
        XCTAssertEqual(session.step, .chooseDrive)
        // The data folder is on the startup disk in the fake.
        session.use(folder: fixture.root)
        XCTAssertEqual(session.driveProblem, DriveTargetProblem.thisMac.message)
        XCTAssertEqual(session.step, .chooseDrive)
    }

    func testCopyDefaultsToEverythingInstalledAndChecksSpace() {
        volumes.mounted = [stick(.exfat)]
        let session = copySession()
        session.use(folder: fixture.drive)
        XCTAssertNil(session.driveProblem)
        XCTAssertEqual(session.step, .chooseContents)
        XCTAssertEqual(session.selected, ["tiny-model", "wikimed", "map-world"])
        XCTAssertTrue(session.space.fits)

        var small = stick(.exfat)
        small.freeBytes = 1_000
        volumes.mounted = [small]
        XCTAssertFalse(session.space.fits)
        XCTAssertTrue(session.space.sentence(place: "The drive").hasPrefix("Needs "))
    }

    func testCopyThenInstallFromTheDrive() async throws {
        volumes.mounted = [stick(.apfs)]
        let copy = copySession()
        copy.use(folder: fixture.drive)
        copy.start()
        try await waitUntil {
            if case .done = copy.step { return true }
            return false
        }
        guard case .done(let made) = copy.step else { return XCTFail("copy didn't finish") }
        XCTAssertTrue(made.isComplete)

        let paths = try fixture.receiver()
        let registered = Box<[String]>([])
        let install = DriveInstallSession(
            catalog: fixture.catalog, paths: paths, physicalBytes: DriveFixture.sixteenGB, freeBytes: { 1_000 * RecommendedLibrary.gigabyte },
            source: .folder(fixture.drive), fromOnboarding: true,
            register: { item in registered.value.append(item.id) }
        )
        try await waitUntil { install.step == .review }
        XCTAssertEqual(install.selected, ["tiny-model", "wikimed", "map-world"])
        install.start()
        try await waitUntil {
            if case .done = install.step { return true }
            return false
        }
        XCTAssertEqual(install.step, .done(DriveImportResult(installed: ["tiny-model", "wikimed", "map-world"], failed: [])))
        XCTAssertEqual(registered.value, ["tiny-model", "wikimed", "map-world"])
    }

    func testInstallSaysPlainlyWhenAFolderIsNotADrive() {
        let install = DriveInstallSession(
            catalog: fixture.catalog, paths: DriveImportPaths(root: fixture.root), source: .folder(fixture.root), fromOnboarding: false
        ) { _ in }
        XCTAssertEqual(install.step, .choose)
        XCTAssertNotNil(install.problem)
    }
}
