import XCTest

@testable import Almanac

/// "Update Library automatically": which installed files have a newer edition, which updates
/// start by themselves, how a new edition is swapped in, and what a crash partway leaves.
final class LibraryUpdateTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000

    private func catalog() throws -> Catalog {
        try JSONDecoder().decode(
            Catalog.self,
            from: Data(
                """
                {"version": 1, "minMemoryGB": 16, "models": [], "library": [
                  {"id": "wikipedia", "name": "Wikipedia", "required": false, "source": "kiwix", "default": "text",
                   "chooseOne": {"mini": {"kiwixName": "wikipedia_en_all", "flavour": "mini", "bytes": 12000000000, "label": "Summaries"},
                                 "text": {"kiwixName": "wikipedia_en_all", "flavour": "nopic", "bytes": 52000000000, "label": "Text only"}}},
                  {"id": "wikimed", "name": "WikiMed", "required": false, "source": "kiwix",
                   "kiwixName": "wikipedia_en_medicine", "flavour": "nopic", "bytes": 1000000000,
                   "earlier": [{"kiwixName": "wikipedia_en_medicine", "flavour": "mini", "bytes": 174000000}]},
                  {"id": "ifixit", "name": "iFixit", "required": false, "source": "kiwix", "kiwixName": "ifixit_en_all", "flavour": "", "bytes": 3000000000},
                  {"id": "practical-qa", "name": "Practical Q&A", "required": false, "source": "kiwix", "bytes": 300,
                   "members": [{"kiwixName": "a.stackexchange.com_en_all", "flavour": "", "bytes": 100},
                               {"kiwixName": "b.stackexchange.com_en_all", "flavour": "", "bytes": 200}]},
                  {"id": "map-world", "name": "World", "required": false, "source": "pmtiles", "bytes": 500,
                   "map": {"url": "https://example.org/world.pmtiles"}}
                ]}
                """.utf8))
    }

    private func update(_ item: String, bytes: Int64, file: String = "x_2026-01.zim") -> LibraryUpdate {
        LibraryUpdate(
            itemID: item, variant: CatalogZimVariant(kiwixName: item, flavour: "", bytes: bytes), installedFile: "x_2025-01.zim",
            newFile: file, bytes: bytes)
    }

    private let idle = LibraryUpdatePlanner.Idle(online: true, metered: false, generating: false, downloading: false, onboarding: false)

    // MARK: Editions

    func testAnEditionIsTheDateAfterTheNameAndFlavour() {
        XCTAssertEqual(LibraryEdition.date(ofFile: "wikipedia_en_all_nopic_2026-10.zim", prefix: "wikipedia_en_all_nopic_"), "2026-10")
        XCTAssertEqual(LibraryEdition.date(ofFile: "ifixit_en_all_2025-06.zim", prefix: "ifixit_en_all_"), "2025-06")
        XCTAssertNil(LibraryEdition.date(ofFile: "ifixit_en_all_maxi_2026-01.zim", prefix: "ifixit_en_all_"), "another flavour")
        XCTAssertNil(LibraryEdition.date(ofFile: "wikipedia_en_all_maxi_2026-10.zim", prefix: "wikipedia_en_all_nopic_"))
        XCTAssertNil(LibraryEdition.date(ofFile: "wikipedia_en_all_nopic_2026-10.zim.new", prefix: "wikipedia_en_all_nopic_"))
        XCTAssertNil(LibraryEdition.date(ofFile: "my-own-file.zim", prefix: "wikipedia_en_all_nopic_"))
        XCTAssertTrue(LibraryEdition.isNewer("a_x_2026-01.zim", than: "a_x_2025-12.zim", prefix: "a_x_"))
        XCTAssertFalse(LibraryEdition.isNewer("a_x_2025-12.zim", than: "a_x_2025-12.zim", prefix: "a_x_"))
        XCTAssertFalse(LibraryEdition.isNewer("a_x_2025-11.zim", than: "a_x_2025-12.zim", prefix: "a_x_"))
        XCTAssertFalse(LibraryEdition.isNewer("a_y_2027-01.zim", than: "a_x_2025-12.zim", prefix: "a_x_"), "another flavour")
    }

    func testInstalledFilesAreCatalogEditionsNewestFirst() throws {
        let files: [String: Int64] = [
            "wikipedia_en_all_mini_2026-01.zim": 11 * gb,
            "wikipedia_en_medicine_mini_2025-03.zim": 170_000_000,
            "ifixit_en_all_2025-01.zim": 2 * gb,
            "ifixit_en_all_2025-06.zim": 3 * gb,
            "ifixit_en_all_maxi_2026-01.zim": 9 * gb,
            "a.stackexchange.com_en_all_2025-10.zim": 100,
            "my-own-library.zim": 5,
        ]
        let installed = LibraryUpdatePlanner.installed(catalog: try catalog(), files: files)
        XCTAssertEqual(
            installed.map(\.fileName),
            [
                "wikipedia_en_all_mini_2026-01.zim", "wikipedia_en_medicine_mini_2025-03.zim", "ifixit_en_all_2025-06.zim",
                "a.stackexchange.com_en_all_2025-10.zim",
            ])
        XCTAssertEqual(installed.map(\.itemID), ["wikipedia", "wikimed", "ifixit", "practical-qa"])
        XCTAssertEqual(installed[1].variant.flavour, "mini", "an earlier edition is still a file on this Mac")
        XCTAssertEqual(installed[2].bytes, 3 * gb)
    }

    // MARK: What counts as an update

    func testANewerEditionOfTheSameNameAndFlavourIsAnUpdate() throws {
        let installed = LibraryUpdatePlanner.installed(
            catalog: try catalog(),
            files: ["wikipedia_en_all_mini_2026-01.zim": 13 * gb, "ifixit_en_all_2025-06.zim": 2 * gb, "b.stackexchange.com_en_all_2025-10.zim": 150])
        let updates = LibraryUpdatePlanner.available(
            installed: installed,
            newest: [
                "wikipedia_en_all_mini_": "wikipedia_en_all_mini_2026-06.zim",
                "ifixit_en_all_": "ifixit_en_all_2025-06.zim",
                "b.stackexchange.com_en_all_": "b.stackexchange.com_en_all_2026-02.zim",
            ])
        XCTAssertEqual(updates.map(\.newFile), ["wikipedia_en_all_mini_2026-06.zim", "b.stackexchange.com_en_all_2026-02.zim"])
        // Summaries stay summaries; text only isn't touched.
        XCTAssertEqual(updates[0].variant.flavour, "mini")
        XCTAssertEqual(updates[0].installedFile, "wikipedia_en_all_mini_2026-01.zim")
        XCTAssertEqual(updates[0].bytes, 13 * gb, "the bigger of the catalog's size and the file in use")
        XCTAssertEqual(updates[1].itemID, "practical-qa")
        XCTAssertEqual(updates[1].bytes, 200)
        XCTAssertEqual(updates[1].groupID, "practical-qa:update:b.stackexchange.com_en_all_")
    }

    func testOlderOrOtherFlavoursAreNoUpdate() throws {
        let installed = LibraryUpdatePlanner.installed(
            catalog: try catalog(), files: ["wikipedia_en_all_nopic_2026-06.zim": 52 * gb, "wikipedia_en_medicine_mini_2025-03.zim": 1])
        let updates = LibraryUpdatePlanner.available(
            installed: installed,
            newest: [
                "wikipedia_en_all_nopic_": "wikipedia_en_all_nopic_2026-01.zim",
                // Kiwix without that flavour any more: the lookup falls back to another one.
                "wikipedia_en_medicine_mini_": "wikipedia_en_medicine_nopic_2026-10.zim",
            ])
        XCTAssertEqual(updates, [])
    }

    /// The lookup Get uses falls back to another flavour when the one asked for is gone, which
    /// must never turn WikiMed's mini into text only by itself ("Get full version" does that).
    func testWikiMedsMiniIsNeverUpdatedToTheFullVersion() throws {
        let opds = #"<link href="https://download.kiwix.org/zim/wikipedia/wikipedia_en_medicine_nopic_2026-10.zim.meta4"/>"#
        let found = try XCTUnwrap(try DownloadManager.kiwixFile(inOPDS: opds, flavour: "mini"))
        let catalog = CatalogStore.bundled()
        let wikimed = try XCTUnwrap(catalog.library.first { $0.id == "wikimed" })
        let mini = try XCTUnwrap(wikimed.earlier?.first)
        let installed = LibraryUpdatePlanner.installed(catalog: catalog, files: ["\(mini.filePrefix)2025-03.zim": mini.bytes])
        XCTAssertEqual(installed.map(\.itemID), ["wikimed"])
        let none = LibraryUpdatePlanner.available(installed: installed, newest: [mini.filePrefix: found.file.lastPathComponent])
        XCTAssertEqual(none, [])
        // A newer mini, though, is an update of the same edition.
        let newer = LibraryUpdatePlanner.available(installed: installed, newest: [mini.filePrefix: "\(mini.filePrefix)2026-01.zim"])
        XCTAssertEqual(newer.map(\.variant), [mini])
    }

    func testEveryCatalogLibraryFileCanBeUpdated() throws {
        let catalog = CatalogStore.bundled()
        var files: [String: Int64] = [:]
        for item in catalog.library where item.source == "kiwix" {
            for variant in item.editions { files["\(variant.filePrefix)2025-01.zim"] = 1 }
        }
        let installed = LibraryUpdatePlanner.installed(catalog: catalog, files: files)
        XCTAssertEqual(installed.count, Set(files.keys).count, "every edition is recognised, none taken for another")
        let newest = Dictionary(uniqueKeysWithValues: installed.map { ($0.variant.filePrefix, "\($0.variant.filePrefix)2026-01.zim") })
        let updates = LibraryUpdatePlanner.available(installed: installed, newest: newest)
        XCTAssertEqual(updates.count, installed.count)
        for update in updates {
            XCTAssertEqual(LibraryEdition.date(ofFile: update.newFile, prefix: update.variant.filePrefix), "2026-01")
            XCTAssertTrue(LibraryUpdate.isUpdateDownload(update.groupID))
            XCTAssertEqual(update.groupID.split(separator: ":").first.map(String.init), update.itemID)
        }
        XCTAssertFalse(installed.contains { $0.itemID.hasPrefix("map-") }, "maps are left alone")
    }

    // MARK: What starts by itself

    func testNothingStartsWithTheSettingOffOrWhenBusy() {
        let available = [update("a", bytes: gb)]
        let free = 100 * gb
        XCTAssertEqual(
            LibraryUpdatePlanner.plan(available: available, autoUpdate: true, idle: idle, busyItems: [], declined: [], freeBytes: free).count, 1)
        XCTAssertEqual(
            LibraryUpdatePlanner.plan(available: available, autoUpdate: false, idle: idle, busyItems: [], declined: [], freeBytes: free), [])
        let busy: [LibraryUpdatePlanner.Idle] = [
            .init(online: false, metered: false, generating: false, downloading: false, onboarding: false),
            .init(online: true, metered: true, generating: false, downloading: false, onboarding: false),
            .init(online: true, metered: false, generating: true, downloading: false, onboarding: false),
            .init(online: true, metered: false, generating: false, downloading: true, onboarding: false),
            .init(online: true, metered: false, generating: false, downloading: false, onboarding: true),
        ]
        for state in busy {
            XCTAssertEqual(
                LibraryUpdatePlanner.plan(available: available, autoUpdate: true, idle: state, busyItems: [], declined: [], freeBytes: free), [],
                "\(state)")
        }
    }

    func testTheUsersOwnDownloadsAndCancelledEditionsAreLeftAlone() {
        let available = [update("a", bytes: gb), update("b", bytes: gb, file: "b_2026-01.zim"), update("c", bytes: gb)]
        let plan = LibraryUpdatePlanner.plan(
            available: available, autoUpdate: true, idle: idle, busyItems: ["a"], declined: ["b_2026-01.zim"], freeBytes: 100 * gb)
        XCTAssertEqual(plan.map(\.itemID), ["c"])
    }

    func testUpdatesLeaveFiftyGigabytesFreeSmallestFirst() {
        let available = [update("big", bytes: 5 * gb), update("mid", bytes: 4 * gb), update("small", bytes: 3 * gb)]
        let plan = LibraryUpdatePlanner.plan(
            available: available, autoUpdate: true, idle: idle, busyItems: [], declined: [], freeBytes: 60 * gb)
        XCTAssertEqual(plan.map(\.itemID), ["small", "mid"], "5 GB more would leave less than 50 GB")
        let exact = LibraryUpdatePlanner.plan(
            available: [update("a", bytes: 10 * gb)], autoUpdate: true, idle: idle, busyItems: [], declined: [], freeBytes: 60 * gb)
        XCTAssertEqual(exact.count, 1, "exactly 50 GB left is fine")
        XCTAssertEqual(
            LibraryUpdatePlanner.plan(available: available, autoUpdate: true, idle: idle, busyItems: [], declined: [], freeBytes: 52 * gb), [])
        XCTAssertEqual(
            LibraryUpdatePlanner.plan(available: available, autoUpdate: true, idle: idle, busyItems: [], declined: [], freeBytes: 10 * gb), [])
        XCTAssertTrue(LibraryUpdatePlanner.fits(update("a", bytes: 5 * gb), freeBytes: 6 * gb), "Update in Settings needs only room for the file")
        XCTAssertFalse(LibraryUpdatePlanner.fits(update("a", bytes: 5 * gb), freeBytes: 4 * gb))
    }

    func testKiwixIsAskedAtMostOnceADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(LibraryUpdatePlanner.isCheckDue(lastCheck: nil, now: now), "the first launch")
        XCTAssertFalse(LibraryUpdatePlanner.isCheckDue(lastCheck: now.addingTimeInterval(-23 * 3600), now: now))
        XCTAssertTrue(LibraryUpdatePlanner.isCheckDue(lastCheck: now.addingTimeInterval(-24 * 3600), now: now))
        XCTAssertTrue(LibraryUpdatePlanner.isCheckDue(lastCheck: now.addingTimeInterval(3600), now: now), "the clock moved back")
    }

    func testOlderPreferencesAndDownloadRecordsStillLoad() throws {
        // What Almanac 0.3.0 wrote: every non-optional key, and the optional ones that were set.
        let old = Data(
            """
            {"onboardingComplete": true, "activeModelID": "qwen3.5-9b", "wikipediaChoice": "text", "autoUpdateLibrary": false,
             "useTestWikipedia": false, "libraryLanguage": "en"}
            """.utf8)
        let prefs = try JSONDecoder().decode(AppPreferences.self, from: old)
        XCTAssertNil(prefs.lastLibraryUpdateCheck)
        XCTAssertNil(prefs.declinedLibraryUpdates)
        XCTAssertFalse(prefs.autoUpdateLibrary)
        let record = try JSONDecoder().decode(
            DownloadRecord.self,
            from: Data(
                """
                {"id": "wikimed", "kind": "library", "catalogID": "wikimed", "label": "WikiMed", "totalBytes": 1,
                 "downloadedBytes": 0, "files": [], "userPaused": false}
                """.utf8))
        XCTAssertNil(record.replaces)
    }

    // MARK: Swapping in

    private var dir: URL!
    private var library: URL!
    private var staging: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-update-\(UUID())", isDirectory: true)
        library = dir.appendingPathComponent("library", isDirectory: true)
        staging = dir.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    private func write(_ name: String, in folder: URL, _ text: String = "zim") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private let prefix = "wikipedia_en_all_nopic_"

    func testANewEditionReplacesTheOldOnceItOpens() throws {
        let old = try write("wikipedia_en_all_nopic_2026-01.zim", in: library, "old")
        let staged = try write("wikipedia_en_all_nopic_2026-06.zim.new", in: staging, "new")
        var opened: [String] = []
        var closed: [String] = []
        let outcome = LibraryEditionFiles.replace(
            old: old, staged: staged, prefix: prefix, library: library,
            open: { url in
                // The old one is still there, and still open, while the new one opens.
                XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
                opened.append(url.lastPathComponent)
            },
            closeOld: { closed.append($0.lastPathComponent) })
        XCTAssertEqual(outcome, .replaced)
        XCTAssertEqual(opened, ["wikipedia_en_all_nopic_2026-06.zim"])
        XCTAssertEqual(closed, ["wikipedia_en_all_nopic_2026-01.zim"])
        XCTAssertEqual(names(library), ["wikipedia_en_all_nopic_2026-06.zim"], "one edition")
        XCTAssertEqual(names(staging), [])
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("wikipedia_en_all_nopic_2026-06.zim"), encoding: .utf8), "new")
    }

    func testANewEditionThatDoesntOpenLeavesTheOldOne() throws {
        let old = try write("wikipedia_en_all_nopic_2026-01.zim", in: library, "old")
        let staged = try write("wikipedia_en_all_nopic_2026-06.zim.new", in: staging)
        var closed = false
        let outcome = LibraryEditionFiles.replace(
            old: old, staged: staged, prefix: prefix, library: library,
            open: { _ in throw CocoaError(.fileReadCorruptFile) }, closeOld: { _ in closed = true })
        XCTAssertEqual(outcome, .keptOld)
        XCTAssertFalse(closed)
        XCTAssertEqual(names(library), ["wikipedia_en_all_nopic_2026-01.zim"])
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "old")
        XCTAssertEqual(names(staging), [])
    }

    func testOnlyANewerEditionOfTheSameFlavourIsSwappedIn() throws {
        let old = try write("wikipedia_en_all_nopic_2026-06.zim", in: library)
        for name in ["wikipedia_en_all_nopic_2026-06.zim.new", "wikipedia_en_all_nopic_2026-01.zim.new", "wikipedia_en_all_mini_2026-10.zim.new"] {
            let staged = try write(name, in: staging)
            let outcome = LibraryEditionFiles.replace(
                old: old, staged: staged, prefix: prefix, library: library, open: { _ in XCTFail("opened \(name)") },
                closeOld: { _ in XCTFail("closed for \(name)") })
            XCTAssertEqual(outcome, .keptOld, name)
        }
        XCTAssertEqual(names(library), ["wikipedia_en_all_nopic_2026-06.zim"])
        XCTAssertEqual(names(staging), [])
    }

    func testAnItemRemovedDuringTheUpdateStaysRemoved() throws {
        let old = library.appendingPathComponent("wikipedia_en_all_nopic_2026-01.zim")
        let staged = try write("wikipedia_en_all_nopic_2026-06.zim.new", in: staging)
        let outcome = LibraryEditionFiles.replace(
            old: old, staged: staged, prefix: prefix, library: library, open: { _ in XCTFail("re-added") }, closeOld: { _ in })
        XCTAssertEqual(outcome, .oldRemoved)
        XCTAssertEqual(names(library), [])
        XCTAssertEqual(names(staging), [])
    }

    func testAFileAlreadyInTheLibraryIsNeverOverwritten() throws {
        let old = try write("wikipedia_en_all_nopic_2026-01.zim", in: library, "old")
        try write("wikipedia_en_all_nopic_2026-06.zim", in: library, "there")
        let staged = try write("wikipedia_en_all_nopic_2026-06.zim.new", in: staging, "new")
        let outcome = LibraryEditionFiles.replace(
            old: old, staged: staged, prefix: prefix, library: library, open: { _ in XCTFail("opened") }, closeOld: { _ in })
        XCTAssertEqual(outcome, .keptOld)
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("wikipedia_en_all_nopic_2026-06.zim"), encoding: .utf8), "there")
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
    }

    // MARK: After a crash

    func testACrashMidSwapKeepsTheNewestEditionThatOpens() throws {
        try write("wikipedia_en_all_nopic_2026-01.zim", in: library)
        try write("wikipedia_en_all_nopic_2026-06.zim", in: library)
        try write("wikipedia_en_all_maxi_2025-01.zim", in: library)
        try write("ifixit_en_all_2025-06.zim", in: library)
        try write("my-own-library.zim", in: library)
        let removed = LibraryEditionFiles.recover(library: library, prefixes: [prefix, "ifixit_en_all_"]) { _ in true }
        XCTAssertEqual(removed.map(\.lastPathComponent), ["wikipedia_en_all_nopic_2026-01.zim"])
        XCTAssertEqual(
            names(library),
            ["ifixit_en_all_2025-06.zim", "my-own-library.zim", "wikipedia_en_all_maxi_2025-01.zim", "wikipedia_en_all_nopic_2026-06.zim"])
    }

    func testANewEditionThatDoesntOpenIsDroppedAfterACrash() throws {
        try write("wikipedia_en_all_nopic_2026-01.zim", in: library)
        try write("wikipedia_en_all_nopic_2026-06.zim", in: library)
        LibraryEditionFiles.recover(library: library, prefixes: [prefix]) { !$0.lastPathComponent.contains("2026-06") }
        XCTAssertEqual(names(library), ["wikipedia_en_all_nopic_2026-01.zim"])
    }

    func testNothingIsDeletedWhenNoEditionOpens() throws {
        try write("wikipedia_en_all_nopic_2026-01.zim", in: library)
        try write("wikipedia_en_all_nopic_2026-06.zim", in: library)
        XCTAssertEqual(LibraryEditionFiles.recover(library: library, prefixes: [prefix]) { _ in false }, [])
        XCTAssertEqual(names(library).count, 2)
    }

    func testLeftoverStagedFilesAreFoundUnlessADownloadListsThem() throws {
        try write("wikipedia_en_all_nopic_2026-06.zim.new", in: staging)
        try write("wikipedia_en_all_nopic_2026-06.zim.new.partial.json", in: staging)
        try write("ifixit_en_all_2026-01.zim.new.partial", in: staging)
        try write("ifixit_en_all_2026-01.zim.new.partial.json", in: staging)
        try write("map-europe.pmtiles.part", in: staging)
        try write("active.json", in: staging)
        let referenced: Set<String> = [staging.appendingPathComponent("ifixit_en_all_2026-01.zim.new").path]
        let orphans = LibraryEditionFiles.orphanedStaging(in: staging, referenced: referenced)
        XCTAssertEqual(
            orphans.map(\.lastPathComponent).sorted(),
            ["wikipedia_en_all_nopic_2026-06.zim.new", "wikipedia_en_all_nopic_2026-06.zim.new.partial.json"])
    }
}
