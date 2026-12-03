import XCTest

@testable import Almanac

final class CitationSourceTests: XCTestCase {
    private let catalog = CatalogStore.bundled().library

    /// Noon UTC on a day, for an injected "now".
    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    // MARK: Edition dates

    func testEditionReadsTheSameInEveryLocale() {
        XCTAssertEqual(EditionMonth(year: 2026, month: 10).text, "Oct 2026")
        XCTAssertEqual(EditionMonth(year: 2024, month: 3).text, "Mar 2024")
        XCTAssertEqual(EditionMonth(year: 2025, month: 1).text, "Jan 2025")
        XCTAssertEqual(EditionMonth(year: 2025, month: 12).text, "Dec 2025")
        XCTAssertEqual(EditionMonth(year: 2025, month: 9).text, "Sep 2025")
    }

    func testMetadataDates() {
        XCTAssertEqual(EditionMonth.parse(metadataDate: "2026-10-15"), EditionMonth(year: 2026, month: 10))
        XCTAssertEqual(EditionMonth.parse(metadataDate: " 2026-10 "), EditionMonth(year: 2026, month: 10))
        XCTAssertEqual(EditionMonth.parse(metadataDate: "2026-10-15T08:00:00Z"), EditionMonth(year: 2026, month: 10))
        XCTAssertNil(EditionMonth.parse(metadataDate: ""))
        XCTAssertNil(EditionMonth.parse(metadataDate: "2026"))
        XCTAssertNil(EditionMonth.parse(metadataDate: "2026-13-01"))
        XCTAssertNil(EditionMonth.parse(metadataDate: "20261015"))
        XCTAssertNil(EditionMonth.parse(metadataDate: "October 2026"))
    }

    func testFileNameDates() {
        XCTAssertEqual(EditionMonth.parse(fileName: "wikipedia_en_all_nopic_2026-10"), EditionMonth(year: 2026, month: 10))
        XCTAssertEqual(EditionMonth.parse(fileName: "ifixit_en_all_2025-12.zim"), EditionMonth(year: 2025, month: 12))
        XCTAssertNil(EditionMonth.parse(fileName: "my-notes"))
        XCTAssertNil(EditionMonth.parse(fileName: "notes2026-10"))
        XCTAssertNil(EditionMonth.parse(fileName: "wikipedia_en_all_nopic_2026-00"))
        XCTAssertNil(EditionMonth.parse(fileName: "_2026-10"))
    }

    func testMetadataDateComesBeforeTheFileName() {
        let both = CitationSource.resolve(
            archiveID: "wikipedia_en_all_nopic_2026-10", catalog: catalog, metadata: ["Date": "2026-11-02"])
        XCTAssertEqual(both.edition, EditionMonth(year: 2026, month: 11))
        let unreadable = CitationSource.resolve(
            archiveID: "wikipedia_en_all_nopic_2026-10", catalog: catalog, metadata: ["Date": "soon"])
        XCTAssertEqual(unreadable.edition, EditionMonth(year: 2026, month: 10))
        let none = CitationSource.resolve(archiveID: "my-notes", catalog: catalog, metadata: ["Title": "My notes"])
        XCTAssertNil(none.edition)
        XCTAssertEqual(none.label, "My notes")
    }

    // MARK: Age

    func testAnEditionIsOldAfterEighteenMonths() {
        let source = CitationSource(name: "Wikipedia", edition: EditionMonth(year: 2025, month: 4))
        XCTAssertEqual(CitationSource.oldAfterMonths, 18)
        // Apr 2025 → Oct 2026 is 18 months: not yet.
        XCTAssertFalse(source.isOld(now: day(2026, 10, 31)))
        XCTAssertNil(source.ageHint(now: day(2026, 10, 31)))
        XCTAssertEqual(source.detail(now: day(2026, 10, 31)), "Wikipedia · Apr 2025")
        // Nov 2026 is 19.
        XCTAssertTrue(source.isOld(now: day(2026, 11, 1)))
        XCTAssertEqual(source.ageHint(now: day(2026, 11, 1)), "Edition from Apr 2025")
        XCTAssertEqual(source.detail(now: day(2026, 11, 1)), "Wikipedia · Edition from Apr 2025")
        // Across a year boundary, and a recent edition.
        XCTAssertTrue(CitationSource(name: "x", edition: EditionMonth(year: 2024, month: 3)).isOld(now: day(2026, 1, 15)))
        XCTAssertFalse(CitationSource(name: "x", edition: EditionMonth(year: 2026, month: 10)).isOld(now: day(2026, 12, 2)))
    }

    func testUnknownEditionsAndTimelessSourcesAreNeverOld() {
        XCTAssertFalse(CitationSource(name: "Library", edition: nil).isOld(now: day(2030, 1, 1)))
        let books = CitationSource(name: "Classic technology books", edition: EditionMonth(year: 2020, month: 1), timeless: true)
        XCTAssertFalse(books.isOld(now: day(2026, 12, 2)))
        XCTAssertNil(books.ageHint(now: day(2026, 12, 2)))
        XCTAssertEqual(books.detail(now: day(2026, 12, 2)), "Classic technology books · Jan 2020")
    }

    // MARK: Labels

    func testLabels() {
        let now = day(2026, 12, 2)
        let wiki = CitationSource(name: "Wikipedia", edition: EditionMonth(year: 2026, month: 10))
        XCTAssertEqual(wiki.label, "Wikipedia · Oct 2026")
        XCTAssertEqual(wiki.spokenLabel(now: now), "Source: Wikipedia, edition Oct 2026")
        let old = CitationSource(name: "Wikipedia", edition: EditionMonth(year: 2024, month: 3))
        XCTAssertEqual(old.label, "Wikipedia · Mar 2024")
        XCTAssertEqual(old.spokenLabel(now: now), "Source: Wikipedia, older edition from Mar 2024")
        XCTAssertEqual(CitationSource(name: "Library", edition: nil).spokenLabel(now: now), "Source: Library")
    }

    // MARK: Names from the catalog

    func testCatalogItemsUseTheirCatalogName() {
        let wiki = CitationSource.resolve(
            archiveID: "wikipedia_de_all_nopic_2026-10", catalog: catalog, metadata: ["Title": "Wikipedia", "Date": "2026-10-03"])
        XCTAssertEqual(wiki.label, "Wikipedia · Oct 2026")
        XCTAssertFalse(wiki.timeless)
        let top100 = CitationSource.resolve(archiveID: "wikipedia_en_100_full_2026-11", catalog: catalog, metadata: nil)
        XCTAssertEqual(top100.label, "Wikipedia · Nov 2026")
        // WikiMed's file name starts like a Wikipedia's; the longer, its own, wins.
        let med = CitationSource.resolve(
            archiveID: "wikipedia_en_medicine_nopic_2026-09", catalog: catalog,
            metadata: ["Title": "WikiMed Medical Encyclopedia"])
        XCTAssertEqual(med.label, "WikiMed · Sep 2026")
        let earlierMed = CitationSource.resolve(archiveID: "wikipedia_en_medicine_mini_2025-01", catalog: catalog, metadata: nil)
        XCTAssertEqual(earlierMed.name, "WikiMed")
        let voyage = CitationSource.resolve(archiveID: "wikivoyage_en_all_maxi_2026-08", catalog: catalog, metadata: nil)
        XCTAssertEqual(voyage.name, "Wikivoyage")
    }

    func testTheTwoGutenbergFilesHaveTheirOwnNames() {
        let technology = CitationSource.resolve(
            archiveID: "gutenberg_en_lcc-t_2026-03", catalog: catalog,
            metadata: ["Title": "Project Gutenberg Library", "Date": "2026-03-20"])
        let farming = CitationSource.resolve(
            archiveID: "gutenberg_en_lcc-s_2026-03", catalog: catalog,
            metadata: ["Title": "Project Gutenberg Library", "Date": "2026-03-20"])
        XCTAssertEqual(technology.name, "Classic technology books")
        XCTAssertEqual(farming.name, "Classic farming books")
        XCTAssertNotEqual(technology.name, farming.name)
        XCTAssertTrue(technology.timeless)
        XCTAssertTrue(farming.timeless)
        XCTAssertFalse(technology.isOld(now: day(2030, 1, 1)))
    }

    func testTimelessItemsInTheCatalog() {
        let timeless = catalog.filter { $0.timeless == true }.map(\.id)
        XCTAssertEqual(timeless, ["wikisource", "classic-books"])
        let source = CitationSource.resolve(archiveID: "wikisource_en_all_nopic_2023-01", catalog: catalog, metadata: nil)
        XCTAssertEqual(source.name, "Wikisource")
        XCTAssertNil(source.ageHint(now: day(2026, 12, 2)))
        let ifixit = CitationSource.resolve(archiveID: "ifixit_en_all_2024-03", catalog: catalog, metadata: nil)
        XCTAssertEqual(ifixit.ageHint(now: day(2026, 12, 2)), "Edition from Mar 2024")
    }

    func testFilesOfAnItemMadeOfSeveralNameTheirSite() {
        let cooking = CitationSource.resolve(
            archiveID: "cooking.stackexchange.com_en_all_2026-02", catalog: catalog, metadata: ["Title": "Cooking Stack Exchange"])
        XCTAssertEqual(cooking.label, "Practical Q&A: Cooking · Feb 2026")
        let homebrew = CitationSource.resolve(
            archiveID: "homebrew.stackexchange.com_en_all_2026-02", catalog: catalog, metadata: ["Title": "Homebrewing"])
        XCTAssertEqual(homebrew.name, "Practical Q&A: Homebrewing")
        let civ = CitationSource.resolve(archiveID: "wikiciv_en_all_maxi_2026-01", catalog: catalog, metadata: ["Title": "WikiCiv"])
        XCTAssertEqual(civ.name, "Appropriate technology: WikiCiv")
    }

    // MARK: Files the catalog doesn't know, and files that are gone

    func testUserAddedFilesUseTheirOwnTitleAndDate() {
        let added = CitationSource.resolve(
            archiveID: "mythology_en_all_2025-02", catalog: catalog, metadata: ["Title": "Greek Mythology", "Date": "2025-02-11"])
        XCTAssertEqual(added.label, "Greek Mythology · Feb 2025")
        XCTAssertFalse(added.timeless)
        let fixture = CitationSource.resolve(
            archiveID: "wikipedia_en_ray-charles_mini_2026-10", catalog: catalog, metadata: ["Title": "Ray Charles"])
        XCTAssertEqual(fixture.name, "Wikipedia")
    }

    /// A saved conversation whose Library file has since been removed: the citation keeps its
    /// archive id, which still names the source and edition.
    func testRestoredCitationWithMissingFile() {
        let citation = Citation(
            id: "c1", index: 1, title: "Ray Charles", path: "A/Ray_Charles", archiveID: "wikipedia_en_all_nopic_2024-03", snippet: nil)
        let source = CitationSource.resolve(archiveID: citation.archiveID, catalog: catalog, metadata: nil)
        XCTAssertEqual(source.label, "Wikipedia · Mar 2024")
        XCTAssertEqual(source.ageHint(now: day(2026, 12, 2)), "Edition from Mar 2024")
        // A member without its file: the item's name, not a guess at the site's.
        let qa = CitationSource.resolve(archiveID: "diy.stackexchange.com_en_all_2026-02", catalog: catalog, metadata: nil)
        XCTAssertEqual(qa.name, "Practical Q&A")
        // A user's own file that's gone: nothing to go on but the date in its name.
        let unknown = CitationSource.resolve(archiveID: "notes_2026-05", catalog: catalog, metadata: nil)
        XCTAssertEqual(unknown.label, "Library · May 2026")
        let bare = CitationSource.resolve(archiveID: "lib", catalog: catalog, metadata: nil)
        XCTAssertEqual(bare.spokenLabel(now: day(2026, 12, 2)), "Source: Library")
    }

    /// Restored with no Library open at all, the service still answers from the file name.
    @MainActor
    func testServiceResolvesAClosedArchiveFromItsName() {
        let source = LibraryService.shared.citationSource(archiveID: "gutenberg_en_lcc-s_2026-03-missing-test")
        XCTAssertEqual(source.name, "Classic farming books")
        XCTAssertNil(source.edition)
        let dated = LibraryService.shared.citationSource(archiveID: "wikipedia_en_all_maxi_2025-01")
        XCTAssertEqual(dated.label, "Wikipedia · Jan 2025")
    }
}
