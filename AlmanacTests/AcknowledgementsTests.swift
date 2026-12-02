import XCTest

@testable import Almanac

/// Settings › About › Acknowledgements (also Help › Acknowledgements) shows THIRD_PARTY_NOTICES.md.
/// These keep the two in step, and keep the notices in step with what the catalog downloads.
final class AcknowledgementsTests: XCTestCase {
    private var repoNotices: String {
        get throws {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            return try String(contentsOf: root.appendingPathComponent("THIRD_PARTY_NOTICES.md"), encoding: .utf8)
        }
    }

    func testTheAppShipsTheRepositorysNotices() throws {
        let bundled = AboutAlmanac.noticesMarkdown
        XCTAssertFalse(bundled.isEmpty, "THIRD_PARTY_NOTICES.md isn't in the app bundle")
        XCTAssertEqual(bundled, try repoNotices)
    }

    func testNoticesSplitIntoReadingAndLicenseTexts() {
        let notices = Notices.parse(AboutAlmanac.noticesMarkdown)
        XCTAssertFalse(notices.body.hasPrefix("# "), "the page draws its own title")
        for needed in ["CoreKiwix", "libkiwix", "libzim", "MLX", "GRDB", "Sparkle", "MapLibre", "OpenStreetMap", "CC BY-SA 4.0"] {
            XCTAssertTrue(notices.body.contains(needed), needed)
        }
        XCTAssertTrue(notices.body.contains("github.com/kiwix/libkiwix"), "GPL source pointer for CoreKiwix")
        XCTAssertTrue(notices.body.contains(AboutAlmanac.sourceURL.absoluteString), "Almanac's own source")
        let titles = notices.licenses.map(\.title)
        for needed in ["GNU General Public License v3.0", "GNU General Public License v2.0", "Apache License 2.0", "MIT License"] {
            XCTAssertTrue(titles.contains { $0.hasPrefix(needed) }, needed)
        }
        XCTAssertTrue(notices.licenses.allSatisfy { $0.text.count > 200 })
    }

    /// Adding a model or a kind of Library collection means crediting it.
    func testEveryCatalogDownloadIsCredited() throws {
        let notices = try repoNotices.lowercased()
        let catalog = CatalogStore.bundled()
        for model in catalog.models {
            XCTAssertTrue(notices.contains(model.hf.repo.lowercased()), "\(model.hf.repo) is missing from THIRD_PARTY_NOTICES.md")
        }
        for item in catalog.library where item.source == "kiwix" {
            // Every file: a Wikipedia's editions, each file of an item made of several, earlier editions.
            let names = item.editions.map(\.kiwixName)
            XCTAssertFalse(names.isEmpty, item.id)
            for name in names {
                let project = name.split(separator: "_").first.map(String.init) ?? name
                XCTAssertTrue(notices.contains(project.lowercased()), "\(name) is missing from THIRD_PARTY_NOTICES.md")
            }
        }
        if catalog.library.contains(where: { $0.source == "pmtiles" }) {
            for needed in ["openstreetmap", "open database license", "protomaps", "maps-yyyy-mm"] {
                XCTAssertTrue(notices.contains(needed), "map packs need \(needed) in THIRD_PARTY_NOTICES.md")
            }
        }
    }

    func testParse() {
        let markdown = """
            # Third-party notices

            Intro.

            ## License texts

            Applies to all.

            ### MIT License

            ```text
            Permission is hereby granted
            ### not a heading
            ```

            ### Zlib License

            ```text
            zlib text
            ```
            """
        let notices = Notices.parse(markdown)
        XCTAssertEqual(notices.body, "Intro.\n\n## License texts\n\nApplies to all.")
        XCTAssertEqual(
            notices.licenses,
            [
                .init(title: "MIT License", text: "Permission is hereby granted\n### not a heading"),
                .init(title: "Zlib License", text: "zlib text"),
            ])
    }

    func testPrivacyNamesEveryPlaceAlmanacGoesOnline() {
        for place in ["Hugging Face", "Kiwix", "GitHub", "updates", "No analytics"] {
            XCTAssertTrue(AboutAlmanac.privacy.contains(place), place)
        }
    }

    func testVersionLine() {
        XCTAssertEqual(AboutAlmanac.versionLine(version: "0.1.0", build: "12"), "Almanac 0.1.0 (12)")
        XCTAssertEqual(AboutAlmanac.versionLine(version: "0.1.0", build: ""), "Almanac 0.1.0")
        XCTAssertEqual(AboutAlmanac.versionLine(version: "0.1.0", build: "0.1.0"), "Almanac 0.1.0")
        XCTAssertEqual(AboutAlmanac.versionLine(version: "", build: "12"), "Almanac")
        XCTAssertTrue(AboutAlmanac.versionLine.hasPrefix("Almanac \(AboutAlmanac.version)"))
    }
}
