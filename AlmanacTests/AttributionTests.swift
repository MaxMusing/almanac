import XCTest

@testable import Almanac

final class AttributionTests: XCTestCase {
    func testWikipediaCreditsTheEncyclopediaItsLicenseAndEdition() {
        let a = ArticleAttribution.make(
            metadata: ["Title": "Wikipedia", "Creator": "Wikipedia", "Date": "2026-11-01"], fallbackName: "Wikipedia")
        XCTAssertEqual(a.text, "From Wikipedia, the free encyclopedia · CC BY-SA 4.0 · November 2026 edition")
        XCTAssertEqual(a.licenseURL?.absoluteString, "https://creativecommons.org/licenses/by-sa/4.0/")
    }

    /// Metadata as Kiwix ships it: no License key, Creator "Wikipedia", a dated edition.
    func testRealWikipediaMetadata() {
        let top100 = ArticleAttribution.make(
            metadata: ["Title": "Wikipedia 100", "Creator": "Wikipedia", "Date": "2026-11-18"], fallbackName: "Wikipedia")
        XCTAssertEqual(top100.text, "From Wikipedia, the free encyclopedia · CC BY-SA 4.0 · November 2026 edition")
        let mini = ArticleAttribution.make(
            metadata: ["Title": "Ray Charles", "Creator": "Wikipedia", "Date": "2026-10-31"], fallbackName: "Ray Charles")
        XCTAssertEqual(mini.text, "From Wikipedia, the free encyclopedia · CC BY-SA 4.0 · October 2026 edition")
    }

    func testCollectionsCutFromWikipediaCreditWikipedia() {
        let a = ArticleAttribution.make(
            metadata: ["Title": "WikiMed Medical Encyclopedia", "Creator": "Wikipedia", "Date": "2026-10-15"],
            fallbackName: "WikiMed")
        XCTAssertEqual(a.text, "From Wikipedia, the free encyclopedia · CC BY-SA 4.0 · October 2026 edition")
    }

    func testOtherWikimediaProjectsUseTheirOwnName() {
        let a = ArticleAttribution.make(metadata: ["Title": "Wikivoyage", "Creator": "Wikivoyage"], fallbackName: "x")
        XCTAssertEqual(a.text, "From Wikivoyage · CC BY-SA 4.0")
    }

    func testKnownCollectionWithoutLicenseMetadata() {
        let a = ArticleAttribution.make(
            metadata: ["Title": "iFixit in English", "Creator": "iFixit", "Date": "2025-12-21"], fallbackName: "iFixit")
        XCTAssertEqual(a.text, "From iFixit · CC BY-NC-SA 3.0 · December 2025 edition")
        XCTAssertEqual(a.licenseURL?.absoluteString, "https://creativecommons.org/licenses/by-nc-sa/3.0/")
    }

    func testLicenseMetadataWins() {
        let a = ArticleAttribution.make(
            metadata: ["Title": "Field Notes", "Creator": "Someone", "License": "CC-BY-4.0"], fallbackName: "x")
        XCTAssertEqual(a.text, "From Field Notes · CC-BY-4.0")
        XCTAssertEqual(a.licenseURL?.absoluteString, "https://creativecommons.org/licenses/by/4.0/")
    }

    func testUnknownItemFallsBackToItsName() {
        let a = ArticleAttribution.make(metadata: ["Date": "not a date"], fallbackName: "My Notes")
        XCTAssertEqual(a.text, "From My Notes")
        XCTAssertNil(a.license)
        XCTAssertNil(a.edition)
    }

    func testLongLicenseTextIsLeftOut() {
        let a = ArticleAttribution.make(
            metadata: ["Title": "Docs", "License": String(repeating: "terms ", count: 20)], fallbackName: "x")
        XCTAssertNil(a.license)
    }

    func testNonCreativeCommonsLicensesHaveNoLink() {
        XCTAssertNil(ArticleAttribution.creativeCommonsURL("GPL-3.0"))
        XCTAssertNil(ArticleAttribution.creativeCommonsURL("CC0 1.0"))
        XCTAssertNil(ArticleAttribution.creativeCommonsURL("CC BY-XX 4.0"))
    }

    func testScriptIsSafeJavaScript() {
        let a = ArticleAttribution(source: "From \"Quotes\" </script>", license: nil, licenseURL: nil, edition: nil)
        XCTAssertEqual(a.script, #"window.almanacAttribution && almanacAttribution({"source":"From \"Quotes\" <\/script>"});"#)
    }
}
