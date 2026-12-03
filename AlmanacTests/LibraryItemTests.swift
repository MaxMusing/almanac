import XCTest

@testable import Almanac

/// Library items made of several files, and earlier editions that still count: what is
/// installed, what Get fetches next and what the Settings row shows, without a disk.
final class LibraryItemTests: XCTestCase {
    private func item(_ json: String) throws -> CatalogLibraryItem {
        try JSONDecoder().decode(CatalogLibraryItem.self, from: Data(json.utf8))
    }

    private func bundle() throws -> CatalogLibraryItem {
        try item(
            """
            {"id": "practical-qa", "name": "Practical Q&A", "required": false, "source": "kiwix", "bytes": 600,
             "group": "know-how", "onboarding": false,
             "members": [{"kiwixName": "a.stackexchange.com_en_all", "flavour": "", "bytes": 200},
                         {"kiwixName": "b.stackexchange.com_en_all", "flavour": "", "bytes": 100},
                         {"kiwixName": "c_en_all", "flavour": "maxi", "bytes": 300}]}
            """)
    }

    private func wikimed() throws -> CatalogLibraryItem {
        try item(
            """
            {"id": "wikimed", "name": "WikiMed", "required": false, "source": "kiwix",
             "kiwixName": "wikipedia_en_medicine", "flavour": "nopic", "bytes": 1047708672, "description": "Medicine",
             "earlier": [{"kiwixName": "wikipedia_en_medicine", "flavour": "mini", "bytes": 174351360}]}
            """)
    }

    private func present(_ names: Set<String>) -> (CatalogZimVariant) -> Bool {
        { names.contains("\($0.kiwixName)_\($0.flavour)") }
    }

    func testNewFieldsDecodeAndAreOptional() throws {
        let qa = try bundle()
        XCTAssertEqual(qa.group, "know-how")
        XCTAssertEqual(qa.members?.count, 3)
        XCTAssertNil(qa.kiwixName)
        XCTAssertEqual(qa.variants.map(\.kiwixName), ["a.stackexchange.com_en_all", "b.stackexchange.com_en_all", "c_en_all"])
        let plain = try item(
            """
            {"id": "ifixit", "name": "iFixit", "required": false, "source": "kiwix", "kiwixName": "ifixit_en_all", "flavour": ""}
            """)
        XCTAssertNil(plain.group)
        XCTAssertNil(plain.members)
        XCTAssertNil(plain.earlier)
        XCTAssertEqual(plain.variants.map(\.kiwixName), ["ifixit_en_all"])
    }

    func testAnItemMadeOfSeveralFilesIsInstalledOnlyWithAllOfThem() throws {
        let qa = try bundle()
        XCTAssertEqual(qa.installState(existing: present([])), .notInstalled)
        let a = try XCTUnwrap(qa.members?[0])
        let b = try XCTUnwrap(qa.members?[1])
        let c = try XCTUnwrap(qa.members?[2])
        let partly = qa.installState(existing: present(["a.stackexchange.com_en_all_", "c_en_all_maxi"]))
        XCTAssertEqual(partly, .partial(missing: [b]))
        XCTAssertEqual(partly.missingBytes, 100)
        XCTAssertTrue(partly.needsDownload)
        let all = present(["a.stackexchange.com_en_all_", "b.stackexchange.com_en_all_", "c_en_all_maxi"])
        XCTAssertEqual(qa.installState(existing: all), .installed)
        XCTAssertFalse(qa.installState(existing: all).needsDownload)

        // Get fetches the first file not here, one at a time; nothing once all are.
        XCTAssertEqual(qa.nextMember(existing: present([])), a)
        XCTAssertEqual(qa.nextMember(existing: present(["a.stackexchange.com_en_all_"])), b)
        XCTAssertEqual(qa.nextMember(existing: present(["a.stackexchange.com_en_all_", "b.stackexchange.com_en_all_"])), c)
        XCTAssertNil(qa.nextMember(existing: all))
    }

    func testEachFileDownloadsUnderItsOwnID() throws {
        let qa = try bundle()
        let ids = qa.variants.map(qa.groupID(for:))
        XCTAssertEqual(ids, ["practical-qa:a.stackexchange.com_en_all_", "practical-qa:b.stackexchange.com_en_all_", "practical-qa:c_en_all_maxi"])
        XCTAssertEqual(qa.members?.map(\.filePrefix), ["a.stackexchange.com_en_all_", "b.stackexchange.com_en_all_", "c_en_all_maxi_"])
    }

    func testTheRowShowsProgressOverAllTheFiles() throws {
        let qa = try bundle()
        let b = try XCTUnwrap(qa.members?[1])
        var catalog = CatalogStore.bundled()
        catalog.library = [qa, try wikimed()]
        var group = DownloadGroup(id: qa.groupID(for: b), label: qa.name, totalBytes: 100)
        group.completedBytes = 50
        // a (200) is here, b is half way, c (300) is still to come.
        let shown = try XCTUnwrap(ItemDownload.items([group], catalog: catalog, existing: present(["a.stackexchange.com_en_all_"])).first)
        XCTAssertEqual(shown.group.id, group.id, "Pause, Resume and Cancel act on the file downloading")
        XCTAssertEqual(shown.downloadedBytes, 250)
        XCTAssertEqual(shown.totalBytes, 600)
        XCTAssertEqual(shown.fraction, 250.0 / 600.0, accuracy: 0.0001)

        // A single item's download shows as it is.
        let own = DownloadGroup(id: "wikimed", label: "WikiMed", totalBytes: 1000)
        let med = try XCTUnwrap(ItemDownload.items([own], catalog: catalog, existing: present([])).first)
        XCTAssertEqual(med.group, own)
    }

    func testAnEarlierEditionStillCountsAsInstalled() throws {
        let med = try wikimed()
        let mini = try XCTUnwrap(med.earlier?.first)
        XCTAssertEqual(med.installState(existing: present([])), .notInstalled)
        // Only the smaller edition: it works, nothing downloads by itself.
        let old = med.installState(existing: present(["wikipedia_en_medicine_mini"]))
        XCTAssertEqual(old, .earlier(mini))
        XCTAssertFalse(old.needsDownload)
        XCTAssertEqual(med.installState(existing: present(["wikipedia_en_medicine_nopic"])), .installed)
        XCTAssertEqual(
            med.installState(existing: present(["wikipedia_en_medicine_mini", "wikipedia_en_medicine_nopic"])), .installed)
        XCTAssertEqual(med.editions.map(\.flavour), ["nopic", "mini"])
        XCTAssertEqual(med.variants.map(\.flavour), ["nopic"], "only the current edition is downloaded")
        // The two editions are told apart by their file names.
        XCTAssertTrue("wikipedia_en_medicine_mini_2026-10.zim".hasPrefix(mini.filePrefix))
        XCTAssertFalse("wikipedia_en_medicine_nopic_2026-10.zim".hasPrefix(mini.filePrefix))
    }

    func testAWikipediaIsInstalledWithAnyEdition() throws {
        let wiki = try XCTUnwrap(CatalogStore.bundled().library.first { $0.id == "wikipedia" })
        XCTAssertEqual(wiki.installState(existing: present(["wikipedia_en_100_full"])), .installed)
        XCTAssertEqual(wiki.installState(existing: present(["wikipedia_en_all_maxi"])), .installed)
        XCTAssertEqual(wiki.installState(existing: present([])), .notInstalled)
    }

    // MARK: The catalog

    func testKnowHowIsItsOwnSectionOutsideOnboarding() {
        let catalog = CatalogStore.bundled()
        let kiwix = catalog.library.filter { $0.source == "kiwix" && !$0.isWikipedia }
        XCTAssertEqual(catalog.libraryGroups, ["know-how"])
        XCTAssertEqual(kiwix.filter { $0.group == nil }.map(\.id), ["wikimed", "ifixit", "wikivoyage"])
        let knowHow = kiwix.filter { $0.group == "know-how" }
        XCTAssertEqual(knowHow.map(\.id), ["appropriate-technology", "practical-qa", "wikibooks", "wikisource", "classic-books"])
        XCTAssertEqual(
            knowHow.map(\.name), ["Appropriate technology", "Practical Q&A", "Wikibooks", "Wikisource", "Technology and farming books"])
        for item in knowHow {
            XCTAssertEqual(item.onboarding, false, item.id)
            XCTAssertFalse(item.description?.isEmpty ?? true, item.id)
            XCTAssertGreaterThan(item.bytes ?? 0, 0, item.id)
        }
        // Onboarding's "Add if you like" stays short.
        XCTAssertEqual(kiwix.filter { !$0.required && $0.onboarding != false }.map(\.id), ["wikimed", "ifixit", "wikivoyage"])
    }

    func testItemsMadeOfSeveralFilesAddUp() throws {
        let catalog = CatalogStore.bundled()
        let bundles = catalog.library.filter { $0.members != nil }
        XCTAssertEqual(bundles.map(\.id), ["appropriate-technology", "practical-qa", "classic-books"])
        for item in bundles {
            let members = try XCTUnwrap(item.members)
            XCTAssertGreaterThanOrEqual(members.count, 2, item.id)
            XCTAssertNil(item.kiwixName, item.id)
            XCTAssertEqual(item.bytes, members.reduce(0) { $0 + $1.bytes }, item.id)
            XCTAssertEqual(Set(members.map(\.filePrefix)).count, members.count, item.id)
        }
        let qa = try XCTUnwrap(catalog.library.first { $0.id == "practical-qa" })
        XCTAssertEqual(qa.members?.count, 12)
        XCTAssertTrue(qa.members?.allSatisfy { $0.kiwixName.hasSuffix(".stackexchange.com_en_all") && $0.flavour.isEmpty } == true)
        let tools = try XCTUnwrap(catalog.library.first { $0.id == "appropriate-technology" })
        XCTAssertEqual(tools.members?.map(\.kiwixName), ["appropedia_en_all", "energypedia_en_all", "wikiciv_en_all"])
    }

    func testWikiMedIsTheFullTextEditionAndRemembersTheMini() throws {
        let med = try XCTUnwrap(CatalogStore.bundled().library.first { $0.id == "wikimed" })
        XCTAssertEqual(med.kiwixName, "wikipedia_en_medicine")
        XCTAssertEqual(med.flavour, "nopic")
        XCTAssertGreaterThan(med.bytes ?? 0, 900_000_000)
        XCTAssertEqual(med.earlier?.map(\.flavour), ["mini"])
        XCTAssertEqual(med.description, "Medical reference for emergencies and everyday health")
        XCTAssertNotEqual(med.onboarding, false)
    }

    func testLibrarySectionsKeepCatalogOrder() throws {
        var catalog = CatalogStore.bundled()
        catalog.library = [try wikimed(), try bundle(), try bundle()]
        catalog.library[2].id = "other"
        catalog.library[2].group = "tools"
        XCTAssertEqual(catalog.libraryGroups, ["know-how", "tools"])
        XCTAssertEqual(CatalogLibraryItem.groupTitle("know-how"), "Know-how")
    }
}
