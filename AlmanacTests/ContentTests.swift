import XCTest

@testable import Almanac

/// Library languages and map regions: what the catalog offers and what Almanac suggests.
@MainActor
final class ContentTests: XCTestCase {
    private let catalog = CatalogStore.bundled()

    // MARK: Suggested language

    func testLanguageCodesFromPreferredLanguages() {
        XCTAssertEqual(ContentSuggestion.languageCode("de-CH"), "de")
        XCTAssertEqual(ContentSuggestion.languageCode("zh-Hans-CN"), "zh")
        XCTAssertEqual(ContentSuggestion.languageCode("pt_BR"), "pt")
        XCTAssertEqual(ContentSuggestion.languageCode("no"), "nb")
        XCTAssertEqual(ContentSuggestion.languageCode("nb-NO"), "nb")
        XCTAssertEqual(ContentSuggestion.languageCode("iw"), "he")
    }

    func testDefaultLanguageIsTheFirstPreferredOneTheCatalogHas() {
        let available: Set<String> = ["en", "de", "fr", "pt", "zh"]
        XCTAssertEqual(ContentSuggestion.language(preferred: ["de-CH", "en-US"], available: available), "de")
        XCTAssertEqual(ContentSuggestion.language(preferred: ["gsw-CH", "fr-CH"], available: available), "fr")
        XCTAssertEqual(ContentSuggestion.language(preferred: ["en-CA", "fr-CA"], available: available), "en")
        XCTAssertEqual(ContentSuggestion.language(preferred: ["pt-BR"], available: available), "pt")
        XCTAssertEqual(ContentSuggestion.language(preferred: ["kl-GL"], available: available), "en")
        XCTAssertEqual(ContentSuggestion.language(preferred: [], available: available), "en")
    }

    func testSuggestedWikipediaFromTheCatalog() {
        XCTAssertEqual(ContentSuggestion.wikipedia(in: catalog, preferred: ["ja-JP", "en-US"])?.id, "wikipedia-ja")
        XCTAssertEqual(ContentSuggestion.wikipedia(in: catalog, preferred: ["de-AT"])?.id, "wikipedia-de")
        XCTAssertEqual(ContentSuggestion.wikipedia(in: catalog, preferred: ["en-GB"])?.id, "wikipedia")
        XCTAssertEqual(ContentSuggestion.wikipedia(in: catalog, preferred: ["kl-GL"])?.id, "wikipedia")
    }

    func testLanguageNamesAreNativeFirst() {
        XCTAssertEqual(LanguageName.native("de"), "Deutsch")
        XCTAssertEqual(LanguageName.english("de"), "German")
        XCTAssertEqual(LanguageName.label("de"), "Deutsch · German")
        XCTAssertEqual(LanguageName.label("en"), "English")
        XCTAssertEqual(LanguageName.native("es"), "Español")
    }

    // MARK: Suggested map region

    func testRegionFromTimeZone() {
        let cases = [
            "America/Toronto": "map-ontario",
            "America/Los_Angeles": "map-us-ca",
            "America/New_York": "map-us-ny",
            "Europe/Paris": "map-fr-north",
            "Europe/Berlin": "map-de-north",
            "Europe/London": "map-gb",
            "Asia/Tokyo": "map-jp",
            "Asia/Kolkata": "map-in-north",
            "Australia/Melbourne": "map-au-vic",
            "America/Sao_Paulo": "map-br-southeast",
            "Atlantic/Canary": "map-es-canarias",
        ]
        for (zone, pack) in cases {
            // The time zone wins over the region setting.
            XCTAssertEqual(ContentSuggestion.mapRegion(in: catalog, timeZone: zone, region: "NZ")?.id, pack, zone)
        }
    }

    func testRegionFallsBackToTheCountrysMainPack() {
        XCTAssertEqual(ContentSuggestion.mapRegion(in: catalog, timeZone: "Etc/UTC", region: "DE")?.id, "map-de-north")
        XCTAssertEqual(ContentSuggestion.mapRegion(in: catalog, timeZone: "Etc/UTC", region: "us")?.id, "map-us-ca")
        XCTAssertEqual(ContentSuggestion.mapRegion(in: catalog, timeZone: "Etc/UTC", region: "CA")?.id, "map-ontario")
        XCTAssertEqual(ContentSuggestion.mapRegion(in: catalog, timeZone: "Etc/UTC", region: "FR")?.id, "map-fr-north")
        XCTAssertEqual(ContentSuggestion.mapRegion(in: catalog, timeZone: "Etc/UTC", region: "LI")?.id, "map-ch")
    }

    func testRegionFallsBackToTheWorld() {
        XCTAssertEqual(ContentSuggestion.mapRegion(in: catalog, timeZone: "Etc/UTC", region: nil)?.id, "map-world")
        XCTAssertEqual(ContentSuggestion.mapRegion(in: catalog, timeZone: "Antarctica/Troll", region: "AQ")?.id, "map-world")
    }

    func testEveryCountryWithPacksHasOneToSuggest() {
        let packs = MapRegions.packs(in: catalog)
        let countries = Set(packs.flatMap { $0.map?.region?.countries ?? [] })
        for country in countries {
            let pick = ContentSuggestion.mapRegion(in: catalog, timeZone: "Etc/UTC", region: country)
            XCTAssertTrue(pick?.map?.region?.countries.contains(country) == true, country)
        }
    }

    // MARK: Catalog

    func testCatalogDecodesLanguagesAndRegions() {
        let wikipedias = ContentSuggestion.wikipedias(in: catalog)
        XCTAssertGreaterThanOrEqual(wikipedias.count, 25)
        XCTAssertEqual(wikipedias.first?.id, "wikipedia", "English comes first")
        XCTAssertEqual(Set(wikipedias.map(\.wikipediaLanguage)).count, wikipedias.count, "one Wikipedia per language")
        for item in wikipedias {
            XCTAssertFalse(item.chooseOne?.isEmpty ?? true, item.id)
            XCTAssertNotNil(item.chooseOne?[item.default ?? "text"], item.id)
        }
        let ids = catalog.library.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate ids")
        let packs = MapRegions.packs(in: catalog)
        XCTAssertGreaterThan(packs.count, 100)
        for pack in packs {
            let map = try? XCTUnwrap(pack.map)
            XCTAssertTrue(map?.overview == true || map?.region != nil, pack.id)
            if let bbox = map?.recipe?.bbox {
                XCTAssertLessThan(bbox[0], bbox[2], pack.id)
                XCTAssertLessThan(bbox[1], bbox[3], pack.id)
            }
        }
    }

    func testExistingInstallsKeepTheirIDs() throws {
        let english = try XCTUnwrap(catalog.library.first { $0.id == "wikipedia" })
        XCTAssertEqual(english.wikipediaLanguage, "en")
        XCTAssertEqual(english.chooseOne?["text"]?.kiwixName, "wikipedia_en_all")
        XCTAssertEqual(english.chooseOne?["text"]?.flavour, "nopic")
        XCTAssertEqual(english.chooseOne?["images"]?.flavour, "maxi")
        XCTAssertEqual(english.testVariant?.kiwixName, "wikipedia_en_100")

        // Installed packs are found by id (`<id>.pmtiles`), so these ids must stay.
        let ontario = try XCTUnwrap(catalog.library.first { $0.id == "map-ontario" }?.map)
        XCTAssertEqual(ontario.region?.subdivision, "CA-ON")
        XCTAssertTrue(ontario.region?.timeZones?.contains("America/Toronto") == true)
        let world = try XCTUnwrap(catalog.library.first { $0.id == "map-world" }?.map)
        XCTAssertEqual(world.overview, true)
        XCTAssertNotNil(catalog.library.first { $0.id == "map-toronto" })
    }

    func testPacksFetchOnlyTheFontsTheirScriptsNeed() throws {
        let assets = try XCTUnwrap(catalog.mapAssets)
        let base = assets.files.filter { $0.scripts == nil }
        let world = try XCTUnwrap(catalog.library.first { $0.id == "map-world" }?.map)
        XCTAssertEqual(MapLibrary.assetsNeeded(by: world, in: assets).map(\.path), base.map(\.path))
        let egypt = try XCTUnwrap(catalog.library.first { $0.id == "map-eg" }?.map)
        let needed = MapLibrary.assetsNeeded(by: egypt, in: assets)
        XCTAssertGreaterThan(needed.count, base.count)
        XCTAssertTrue(needed.contains { $0.path.hasSuffix("1536-1791.pbf") }, "Arabic glyphs")
        XCTAssertFalse(needed.contains { $0.path.contains("Devanagari") })
    }

    // MARK: Picker list

    func testRegionsGroupByContinentAndFilter() {
        let packs = MapRegions.packs(in: catalog)
        let groups = MapRegions.grouped(packs, firstContinent: "Europe")
        XCTAssertEqual(groups.first?.continent, "Europe")
        XCTAssertEqual(groups.first?.items.first?.id, "map-europe", "the whole continent leads")
        let states = MapRegions.grouped(packs, matching: "united stat").flatMap(\.items)
        XCTAssertTrue(states.contains { $0.id == "map-us-ca" })
        XCTAssertFalse(states.contains { $0.id == "map-gb" })
        XCTAssertEqual(MapRegions.grouped(packs, matching: "sao paulo").flatMap(\.items).first?.id, "map-br-southeast")
        let ontario = packs.first { $0.id == "map-ontario" }
        XCTAssertEqual(ontario.flatMap(MapRegions.place), "Canada")
        XCTAssertNil(packs.first { $0.id == "map-gb" }.flatMap(MapRegions.place))
    }

    // MARK: A Library in other languages

    func testLibraryLanguageFromFileName() {
        XCTAssertEqual(LibraryService.language(ofFile: URL(fileURLWithPath: "/l/wikipedia_de_all_nopic_2026-10.zim")), "de")
        XCTAssertEqual(LibraryService.language(ofFile: URL(fileURLWithPath: "/l/wikipedia_en_100_full_2026-11.zim")), "en")
        XCTAssertNil(LibraryService.language(ofFile: URL(fileURLWithPath: "/l/My Notes.zim")))
        XCTAssertTrue(LibraryService.isWikipedia(title: "维基百科", file: URL(fileURLWithPath: "/l/wikipedia_zh_all_nopic_2026-07.zim")))
    }

    func testSearchToolNamesTheLibrarysLanguageOnlyWhenItIsntEnglish() {
        XCTAssertNil(LibrarySearchTool.languageNote([]))
        XCTAssertNil(LibrarySearchTool.languageNote(["en"]))
        let german = LibrarySearchTool.languageNote(["de"]) ?? ""
        XCTAssertTrue(german.contains("in German"), german)
        XCTAssertTrue(german.contains("user's language"), german)
        let mixed = LibrarySearchTool.languageNote(["de", "en"]) ?? ""
        XCTAssertTrue(mixed.contains("German and English"), mixed)
    }

    func testTermsSplitUnspacedScriptsIntoPairs() {
        let terms = TextMatch.terms("東京都の人口は約1400万人")
        XCTAssertTrue(terms.contains("東京"))
        XCTAssertTrue(terms.contains("京都"))
        XCTAssertTrue(terms.contains("1400"))
        XCTAssertEqual(TextMatch.terms("iPhone手机"), ["iphone", "手机"])
        XCTAssertEqual(TextMatch.terms("Hello world"), ["hello", "world"])
    }

    func testChineseCitationIsCheckedByOverlap() {
        var l = SourceLedger()
        l.add(
            archiveID: "w", path: "长城", title: "长城",
            passage: "长城是中国古代的军事防御工程，总长度超过两万公里。秦始皇统一六国后连接了各国的长城。")
        l.add(archiveID: "w", path: "熊猫", title: "大熊猫", passage: "大熊猫是中国特有的熊科动物，主要以竹子为食。")
        let check = SupportCheck(sources: l.sources, useEmbedding: false)
        let r = CitationResolver.resolve("长城是中国古代的军事防御工程[1]。大熊猫主要吃竹子[2]。", ledger: l, check: check)
        XCTAssertEqual(r.citations.map(\.title), ["长城", "大熊猫"], "\(r.dropped)")
        let wrong = CitationResolver.resolve("秦始皇统一了六国[2]。", ledger: l, check: check)
        XCTAssertFalse(wrong.citations.contains { $0.title == "大熊猫" }, "a sentence the panda article doesn't back")
        XCTAssertTrue(wrong.dropped.contains { $0.hasPrefix("[2] 大熊猫: unsupported") }, "\(wrong.dropped)")
        // With no citation left, the fallback cites the source that does back it.
        XCTAssertEqual(wrong.citations.map(\.title), ["长城"])
        XCTAssertEqual(wrong.text, "秦始皇统一了六国[1]。")
    }

    func testAnswerInAnotherLanguageThanItsSourcesKeepsItsCitation() {
        var l = SourceLedger()
        l.add(
            archiveID: "w", path: "Berlin", title: "Berlin",
            passage:
                "Berlin ist die Hauptstadt der Bundesrepublik Deutschland und mit rund 3,7 Millionen Einwohnern die bevölkerungsreichste Stadt des Landes."
        )
        let source = l.sources[0]
        // The Library says the archive is German; the answer's language comes from the whole answer.
        let english = "Berlin is the capital of Germany and its most populous city [1]. It has about 3.7 million people."
        let check = SupportCheck(sources: l.sources, archiveLanguages: ["w": "de"], answer: english)
        XCTAssertTrue(check.isCrossLanguage(source))
        let r = CitationResolver.resolve(english, ledger: l, check: check)
        XCTAssertEqual(r.citations.map(\.title), ["Berlin"], "\(r.dropped)")

        // In the sources' language, a citation the passage doesn't back is still dropped.
        let german = "Hamburg hat einen großen Hafen am Meer [1]."
        let same = SupportCheck(sources: l.sources, archiveLanguages: ["w": "de"], answer: german)
        XCTAssertFalse(same.isCrossLanguage(source))
        XCTAssertTrue(CitationResolver.resolve(german, ledger: l, check: same).citations.isEmpty)

        // Without the whole answer there's no cross-language leniency.
        XCTAssertFalse(SupportCheck(sources: l.sources, archiveLanguages: ["w": "de"]).isCrossLanguage(source))
    }
}
