import XCTest

@testable import Almanac

/// The names shown for Library files: the catalog's first, the file's own title otherwise.
final class LibraryTitlesTests: XCTestCase {
    func testTheTwoGutenbergCollectionsHaveTheirOwnNames() throws {
        let titles = LibraryTitles(catalog: CatalogStore.bundled())
        let technology = titles.title(fileName: "gutenberg_en_lcc-t_2026-01.zim", fileTitle: "Project Gutenberg Library")
        let farming = titles.title(fileName: "gutenberg_en_lcc-s_2026-01.zim", fileTitle: "Project Gutenberg Library")
        XCTAssertNotEqual(technology, farming)
        XCTAssertEqual(technology, "Classic technology books")
        XCTAssertEqual(farming, "Classic farming books")
        // Every labelled member of the real catalog has a name of its own.
        let catalog = CatalogStore.bundled()
        for item in catalog.library {
            let labels = (item.members ?? []).compactMap(\.label)
            XCTAssertEqual(Set(labels).count, labels.count, item.id)
        }
    }

    func testRealCatalogNames() {
        let titles = LibraryTitles.bundled
        XCTAssertEqual(titles.title(fileName: "wikipedia_en_all_nopic_2026-10.zim", fileTitle: "Wikipedia"), "Wikipedia")
        XCTAssertEqual(titles.title(fileName: "wikipedia_de_all_maxi_2026-10.zim", fileTitle: "Wikipedia"), "Wikipedia")
        XCTAssertEqual(titles.title(fileName: "wikipedia_en_100_full_2026-10.zim", fileTitle: "Wikipedia 100"), "Wikipedia")
        // WikiMed's file name starts like a Wikipedia's but it's its own item, in either edition.
        XCTAssertEqual(titles.title(fileName: "wikipedia_en_medicine_nopic_2026-10.zim", fileTitle: "WikiMed Medical Encyclopedia"), "WikiMed")
        XCTAssertEqual(titles.title(fileName: "wikipedia_en_medicine_mini_2025-01.zim", fileTitle: "WikiMed"), "WikiMed")
        XCTAssertEqual(titles.title(fileName: "ifixit_en_all_2025-12.zim", fileTitle: "iFixit"), "iFixit repair guides")
        // Members without a label keep the file's own (distinct) title.
        XCTAssertEqual(
            titles.title(fileName: "cooking.stackexchange.com_en_all_2026-02.zim", fileTitle: "Seasoned Advice"), "Seasoned Advice")
        XCTAssertEqual(titles.title(fileName: "cooking.stackexchange.com_en_all_2026-02.zim", fileTitle: " "), "Practical Q&A")
        // Files the catalog doesn't know.
        XCTAssertEqual(titles.title(fileName: "my_notes_2026.zim", fileTitle: "My notes"), "My notes")
        XCTAssertEqual(titles.title(fileName: "wikipedia_en_ray-charles_mini_2024-06.zim", fileTitle: "Ray Charles"), "Wikipedia")
        XCTAssertEqual(titles.title(fileName: "untitled.zim", fileTitle: ""), "untitled.zim")
    }

    func testMadeUpCatalog() throws {
        let json = """
            {"version": 1, "minMemoryGB": 16, "models": [], "library": [
              {"id": "books", "name": "Books", "required": false, "source": "kiwix",
               "members": [{"kiwixName": "lib_a", "flavour": "", "bytes": 1, "label": "First shelf"},
                           {"kiwixName": "lib_a", "flavour": "maxi", "bytes": 1, "label": "First shelf, with pictures"},
                           {"kiwixName": "lib_b", "flavour": "", "bytes": 1}]},
              {"id": "guide", "name": "The Guide", "required": false, "source": "kiwix", "kiwixName": "guide_en_all", "flavour": "nopic",
               "earlier": [{"kiwixName": "guide_en_all", "flavour": "mini", "bytes": 1}]},
              {"id": "map", "name": "A map", "required": false, "source": "pmtiles", "bytes": 1,
               "map": {"url": "https://example.com/m.pmtiles"}}
            ]}
            """
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(json.utf8))
        let titles = LibraryTitles(catalog: catalog)
        XCTAssertEqual(titles.title(fileName: "lib_a_2026-01.zim", fileTitle: "Same"), "First shelf")
        // The longer prefix wins: lib_a_maxi_ is also lib_a_.
        XCTAssertEqual(titles.title(fileName: "lib_a_maxi_2026-01.zim", fileTitle: "Same"), "First shelf, with pictures")
        XCTAssertEqual(titles.title(fileName: "lib_b_2026-01.zim", fileTitle: "Shelf B"), "Shelf B")
        XCTAssertEqual(titles.title(fileName: "lib_b_2026-01.zim", fileTitle: ""), "Books")
        XCTAssertEqual(titles.title(fileName: "guide_en_all_nopic_2026-01.zim", fileTitle: "guide"), "The Guide")
        XCTAssertEqual(titles.title(fileName: "guide_en_all_mini_2024-01.zim", fileTitle: "guide"), "The Guide")
        XCTAssertEqual(titles.title(fileName: "other_2026-01.zim", fileTitle: "Other"), "Other")
    }
}
