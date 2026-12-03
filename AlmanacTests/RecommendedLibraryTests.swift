import XCTest

@testable import Almanac

/// The Library onboarding recommends for the space a Mac has, and the queue that downloads it in
/// priority order. Most cases use a small made-up catalog so the sizes are easy to follow:
///
/// - ALWAYS: model 6 GB (or 70 GB), kit 1.3, WikiMed 0.2, world map 0.6, the region's map 0.6
/// - SMALL: Wikipedia text (en 50 GB, es 13, de 18, zh 14), else summaries (en 14, es 4, de 4.7,
///   zh none), Q&A 2
/// - MEDIUM: books 5, iFixit 3.6, Wikivoyage 1.1
/// - LARGE: a bigger Wikipedia edition (en: text 50, with images 120), then up to 3 nearby map packs
///
/// With the 6 GB model the essentials are 8.7 GB; downloads may take half the free space and must
/// leave 50 GB.
@MainActor
final class RecommendedLibraryTests: XCTestCase {
    private let gb = RecommendedLibrary.gigabyte

    // MARK: Made-up catalog

    private func bytes(_ gigabytes: Double) -> Int64 { Int64((gigabytes * 1e9).rounded()) }

    private func rank(_ tier: String, _ order: Int) -> [String: Any] { ["tier": tier, "order": order] }

    private func kiwix(_ id: String, _ gigabytes: Double, _ tier: String, _ order: Int, name: String? = nil) -> [String: Any] {
        [
            "id": id, "name": name ?? id, "required": false, "source": "kiwix", "kiwixName": "\(id)_en_all",
            "flavour": "maxi", "bytes": bytes(gigabytes), "recommended": rank(tier, order),
        ]
    }

    private func wikipedia(_ language: String, text: Double, images: Double, mini: Double? = nil) -> [String: Any] {
        var editions: [String: Any] = [
            "text": ["kiwixName": "wikipedia_\(language)_all", "flavour": "nopic", "bytes": bytes(text), "label": "Text only"],
            "images": ["kiwixName": "wikipedia_\(language)_all", "flavour": "maxi", "bytes": bytes(images), "label": "With images"],
        ]
        if let mini {
            editions["mini"] = ["kiwixName": "wikipedia_\(language)_all", "flavour": "mini", "bytes": bytes(mini), "label": "Summaries"]
        }
        return [
            "id": language == "en" ? "wikipedia" : "wikipedia-\(language)", "name": "Wikipedia", "required": language == "en",
            "source": "kiwix", "language": language, "default": "text", "chooseOne": editions,
            "recommended": ["tier": "small", "order": 10, "upgrade": rank("large", 10)],
        ]
    }

    private func pack(
        _ id: String, _ gigabytes: Double, continent: String, countries: [String], bbox: [Double], timeZones: [String]? = nil,
        onboarding: Bool? = nil
    ) -> [String: Any] {
        var region: [String: Any] = ["continent": continent, "countries": countries]
        if let timeZones { region["timeZones"] = timeZones }
        var item: [String: Any] = [
            "id": id, "name": id, "required": false, "source": "pmtiles", "bytes": bytes(gigabytes),
            "map": ["url": "https://example.com/\(id).pmtiles", "recipe": ["bbox": bbox, "maxzoom": 14], "region": region],
        ]
        if let onboarding { item["onboarding"] = onboarding }
        return item
    }

    private func model(_ id: String, _ gigabytes: Double) -> [String: Any] {
        [
            "id": id, "name": id, "engine": "mlx", "recommendedFor": [16], "bytes": bytes(gigabytes),
            "hf": ["repo": "r/\(id)", "revision": "abc"], "files": [],
        ]
    }

    private lazy var fake: Catalog = {
        let library: [[String: Any]] = [
            wikipedia("en", text: 50, images: 120, mini: 14),
            wikipedia("es", text: 13, images: 36, mini: 4),
            wikipedia("de", text: 18, images: 48, mini: 4.7),
            wikipedia("zh", text: 14, images: 26),
            kiwix("wikimed", 0.2, "always", 20, name: "WikiMed"),
            kiwix("kit", 1.3, "always", 10, name: "Appropriate technology"),
            kiwix("qa", 2, "small", 20, name: "Practical Q&A"),
            kiwix("books", 5, "medium", 10, name: "Wikibooks"),
            kiwix("ifixit", 3.6, "medium", 30, name: "iFixit repair guides"),
            kiwix("wikivoyage", 1.1, "medium", 40, name: "Wikivoyage"),
            kiwix("unranked", 0.1, "medium", 50).filter { $0.key != "recommended" },
            [
                "id": "map-world", "name": "World map", "required": false, "source": "pmtiles", "bytes": bytes(0.6),
                "map": ["url": "https://example.com/w.pmtiles", "overview": true], "recommended": rank("always", 30),
            ],
            pack(
                "map-on", 0.6, continent: "North America", countries: ["CA"], bbox: [-84.8, 41.66, -74.32, 46.6],
                timeZones: ["America/Toronto"]),
            pack(
                "map-toronto", 0.1, continent: "North America", countries: ["CA"], bbox: [-80.0, 43.3, -78.8, 44.1],
                onboarding: false),
            pack("map-ny", 0.7, continent: "North America", countries: ["US"], bbox: [-79.87, 40.39, -71.75, 45.12]),
            pack("map-mi", 0.6, continent: "North America", countries: ["US"], bbox: [-90.52, 41.59, -82.04, 48.41]),
            pack("map-qc", 0.8, continent: "North America", countries: ["CA"], bbox: [-79.87, 44.89, -60.0, 49.5]),
            pack("map-bc", 1.3, continent: "North America", countries: ["CA"], bbox: [-139.17, 48.2, -113.93, 60.11]),
            pack("map-north-america", 0.9, continent: "North America", countries: [], bbox: [-170, 7, -52, 72]),
            pack(
                "map-de", 1.6, continent: "Europe", countries: ["DE"], bbox: [5.75, 47.17, 15.12, 55.16],
                timeZones: ["Europe/Berlin"]),
            pack("map-fr", 1.4, continent: "Europe", countries: ["FR"], bbox: [-4.87, 41.28, 9.66, 51.2]),
        ]
        let json: [String: Any] = [
            "version": 1, "minMemoryGB": 16, "models": [model("small", 6), model("big", 70)], "library": library,
            "recommendedMaps": ["region": rank("always", 40), "nearby": rank("large", 20), "nearbyLimit": 3],
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(Catalog.self, from: data)
    }()

    /// `installed` holds "id" or "id:variant".
    private func recommend(
        _ freeGB: Double, languages: [String] = ["en-CA"], timeZone: String = "America/Toronto", model: String = "small",
        modelInstalled: Bool = false, installed: Set<String> = [], catalog: Catalog? = nil
    ) -> RecommendedLibrary {
        let catalog = catalog ?? fake
        return RecommendedLibrary.choose(
            catalog: catalog, model: catalog.models.first { $0.id == model }!, modelInstalled: modelInstalled,
            freeBytes: bytes(freeGB), preferredLanguages: languages, timeZone: timeZone, region: nil
        ) { item, variant in
            toDownload(item, variant, installed: installed)
        }
    }

    /// The whole item or edition, or nothing when `installed` has it.
    private func toDownload(_ item: CatalogLibraryItem, _ variant: String?, installed: Set<String>) -> Int64 {
        installed.contains(variant.map { "\(item.id):\($0)" } ?? item.id) ? 0 : RecommendedLibrary.bytes(of: item, variant: variant)
    }

    /// The Wikipedia edition picked, or nil.
    private func edition(_ r: RecommendedLibrary) -> String? {
        r.picks.first { $0.item.isWikipedia }?.variant
    }

    private func ids(_ r: RecommendedLibrary) -> [String] {
        r.picks.map { pick in pick.variant.map { "\(pick.id):\($0)" } ?? pick.id }
    }

    // MARK: Budget

    func testAllowanceIsHalfAndLeaves50GBFree() {
        XCTAssertEqual(RecommendedLibrary.allowance(freeBytes: 1_000 * gb), 500 * gb)
        XCTAssertEqual(RecommendedLibrary.allowance(freeBytes: 300 * gb), 150 * gb)
        XCTAssertEqual(RecommendedLibrary.allowance(freeBytes: 100 * gb), 50 * gb, "half and the floor meet at 100 GB")
        XCTAssertEqual(RecommendedLibrary.allowance(freeBytes: 80 * gb), 30 * gb, "the 50 GB floor wins over half")
        XCTAssertEqual(RecommendedLibrary.allowance(freeBytes: 60 * gb), 10 * gb)
        XCTAssertEqual(RecommendedLibrary.allowance(freeBytes: 40 * gb), 0)
        XCTAssertEqual(RecommendedLibrary.allowance(freeBytes: -1), 0)
    }

    func testOneTerabyteGetsEverythingInPriorityOrder() {
        let r = recommend(1_000)
        XCTAssertEqual(
            ids(r),
            [
                "kit", "wikimed", "map-world", "map-on", "wikipedia:images", "qa", "books", "ifixit", "wikivoyage",
                "map-ny", "map-mi", "map-qc",
            ])
        XCTAssertFalse(r.wikipediaSkipped)
        XCTAssertFalse(r.insufficientSpace)
        XCTAssertEqual(r.totalDownloadBytes, bytes(6 + 1.3 + 0.2 + 0.6 + 0.6 + 120 + 2 + 5 + 3.6 + 1.1 + 0.7 + 0.6 + 0.8))
    }

    func testPicksFollowTheTiers() {
        for free in [60.0, 80, 100, 120, 130, 300, 1_000] {
            let r = recommend(free)
            let tiers = r.picks.map(\.tier)
            XCTAssertEqual(tiers, tiers.sorted(), "\(free) GB")
        }
    }

    func testWikipediaEditionFollowsTheSpace() {
        // 60 GB: 1.3 GB left after the essentials, so no Wikipedia at all.
        XCTAssertTrue(recommend(60).wikipediaSkipped)
        // 80 GB: 30 GB allowed. Text (50) doesn't fit, the summaries (14) do.
        XCTAssertEqual(ids(recommend(80)), ["kit", "wikimed", "map-world", "map-on", "wikipedia:mini", "qa", "books"])
        XCTAssertEqual(edition(recommend(100)), "mini")
        // 120 and 130 GB: text (50) would fit where it stands, but not with every guide ranked
        // before the LARGE tier (20.4 GB with the essentials), so the summaries and all the guides.
        let all = ["kit", "wikimed", "map-world", "map-on", "wikipedia:mini", "qa", "books", "ifixit", "wikivoyage", "map-ny", "map-mi", "map-qc"]
        XCTAssertEqual(ids(recommend(120)), all)
        XCTAssertEqual(ids(recommend(130)), all)
        XCTAssertEqual(edition(recommend(200)), "text")
        XCTAssertEqual(edition(recommend(260)), "text", "images would need 70 GB more than text")
        XCTAssertEqual(edition(recommend(300)), "images")
    }

    func testTextTakesOverFromTheSummariesExactlyWhereItFits() {
        // Text comes once half the free space holds it with everything ranked before the LARGE
        // tier: 2 × (20.4 + 50) = 140.8 GB. Text then leaves room for every guide.
        XCTAssertEqual(edition(recommend(140.7)), "mini")
        XCTAssertEqual(edition(recommend(140.8)), "text")
        XCTAssertEqual(ids(recommend(140.8)), ["kit", "wikimed", "map-world", "map-on", "wikipedia:text", "qa", "books", "ifixit", "wikivoyage"])
        XCTAssertEqual(recommend(140.8).totalDownloadBytes, bytes(70.4))
        // Images replace text once the extra 70 GB fits on top of the 70.4 GB before them: 2 × 140.4 = 280.8 GB.
        XCTAssertEqual(edition(recommend(280.7)), "text")
        XCTAssertEqual(edition(recommend(280.8)), "images")
    }

    func testNeverTwoWikipedias() {
        for free in stride(from: 50.0, through: 400, by: 2.5) {
            for languages in [["en-CA"], ["es-ES"], ["zh-Hans-CN"]] {
                let picked = recommend(free, languages: languages).picks.filter { $0.item.isWikipedia }
                XCTAssertLessThanOrEqual(picked.count, 1, "\(free) GB, \(languages)")
            }
        }
    }

    func testSkippedWikipediaQuotesItsSmallestEdition() {
        let r = recommend(70)
        XCTAssertTrue(r.wikipediaSkipped)
        XCTAssertEqual(r.wikipediaNote, "Wikipedia needs about 14 GB. Add it in Customize.")
        XCTAssertEqual(r.selection.wikipediaKey, "none")
        XCTAssertEqual(recommend(70, languages: ["zh-Hans-CN"]).wikipediaNote, "Chinese Wikipedia needs about 14 GB. Add it in Customize.")
    }

    func testSkippedItemsLetLaterSmallerOnesIn() {
        // 60 GB: 10 GB allowed and 8.7 GB of essentials. Q&A (2 GB) comes first but doesn't
        // fit; Wikivoyage (1.1 GB), much later, does.
        let r = recommend(60)
        XCTAssertEqual(ids(r), ["kit", "wikimed", "map-world", "map-on", "wikivoyage"])
        XCTAssertLessThanOrEqual(r.totalDownloadBytes, 10 * gb)
        // With the model already here: Q&A and books fill it, and nothing after them fits.
        XCTAssertEqual(ids(recommend(60, modelInstalled: true)), ["kit", "wikimed", "map-world", "map-on", "qa", "books"])
    }

    func testFreeSpaceNeverDropsBelow50GBAndStaysWithinHalf() {
        for free in [56.0, 60, 75, 80, 100, 117, 120, 130, 140.8, 160, 200, 300, 1_000, 4_000] {
            for model in ["small", "big"] {
                let r = recommend(free, model: model)
                guard !r.insufficientSpace else { continue }
                XCTAssertGreaterThanOrEqual(r.freeBytes - r.totalDownloadBytes, RecommendedLibrary.keepFree, "\(free) GB, \(model)")
                XCTAssertLessThanOrEqual(
                    r.totalDownloadBytes, max(RecommendedLibrary.allowance(freeBytes: r.freeBytes), r.essentialBytes), "\(free) GB, \(model)")
            }
        }
    }

    // MARK: The floor

    func testEssentialsAreRecommendedPastHalfWhenTheyFit() {
        // 125 GB: half is 62.5 GB, the essentials with a 70 GB model are 72.7 GB, and 75 GB is free to use.
        let r = recommend(125, model: "big")
        XCTAssertFalse(r.insufficientSpace)
        XCTAssertEqual(ids(r), ["kit", "wikimed", "map-world", "map-on"])
        XCTAssertEqual(r.totalDownloadBytes, bytes(70 + 1.3 + 0.2 + 0.6 + 0.6))
        XCTAssertTrue(r.wikipediaSkipped)
    }

    func testTooLittleSpacePicksNothing() {
        for free in [55.0, 20, 0] {
            let r = recommend(free)
            XCTAssertTrue(r.insufficientSpace, "\(free) GB")
            XCTAssertEqual(r.picks.count, 0, "\(free) GB")
            XCTAssertEqual(r.essentialBytes, bytes(6 + 1.3 + 0.2 + 0.6 + 0.6))
            XCTAssertNil(r.wikipediaNote, "the space message says it all")
            XCTAssertTrue(r.insufficientNote.hasPrefix("Almanac needs about 59 GB free: 8.7 GB to download"), r.insufficientNote)
        }
        XCTAssertFalse(recommend(60).insufficientSpace)
    }

    func testTooLittleSpaceKeepsWhatsAlreadyHere() {
        let r = recommend(20, installed: ["wikimed", "wikipedia:text"])
        XCTAssertTrue(r.insufficientSpace)
        XCTAssertEqual(ids(r), ["wikimed", "wikipedia:text"])
        XCTAssertEqual(r.totalDownloadBytes, bytes(6))
        XCTAssertEqual(ids(recommend(20, installed: ["wikipedia:mini"])), ["wikipedia:mini"])
    }

    // MARK: Already installed

    func testInstalledItemsCostNothingAndStay() {
        let r = recommend(60, modelInstalled: true, installed: ["books", "wikipedia:text", "map-world"])
        XCTAssertEqual(r.modelBytes, 0)
        XCTAssertTrue(ids(r).contains("books"))
        XCTAssertTrue(ids(r).contains("wikipedia:text"), "already here, so not skipped")
        XCTAssertFalse(r.wikipediaSkipped)
        XCTAssertEqual(r.picks.first { $0.id == "books" }?.bytes, 0)
        XCTAssertEqual(r.picks.first { $0.id == "map-world" }?.bytes, 0)
    }

    func testAnInstalledEditionIsKeptOrUpgradedNeverDoubled() {
        // Summaries here: kept while nothing bigger fits, replaced by images once their 120 GB does.
        let kept = recommend(130, installed: ["wikipedia:mini"])
        XCTAssertEqual(kept.picks.filter { $0.item.isWikipedia }.map(\.variant), ["mini"])
        XCTAssertEqual(kept.picks.first { $0.item.isWikipedia }?.bytes, 0)
        let upgraded = recommend(300, installed: ["wikipedia:mini"])
        XCTAssertEqual(upgraded.picks.filter { $0.item.isWikipedia }.map(\.variant), ["images"])
        XCTAssertEqual(upgraded.picks.first { $0.item.isWikipedia }?.bytes, bytes(120))
        // Text here: images at 1 TB, one copy.
        let fromText = recommend(1_000, installed: ["wikipedia:text"])
        XCTAssertEqual(fromText.picks.filter { $0.item.isWikipedia }.map(\.variant), ["images"])
    }

    func testInstalledImagesStay() {
        let r = recommend(120, installed: ["wikipedia:images"])
        XCTAssertTrue(ids(r).contains("wikipedia:images"))
        XCTAssertEqual(r.picks.first { $0.id == "wikipedia" }?.bytes, 0)
        XCTAssertFalse(ids(r).contains("wikipedia:mini"))
    }

    // MARK: Language

    func testWikipediaFollowsTheLanguage() {
        let cases = ["es-ES": "wikipedia-es", "de-DE": "wikipedia-de", "zh-Hans-CN": "wikipedia-zh", "kl-GL": "wikipedia"]
        for (language, id) in cases {
            let small = recommend(300, languages: [language])
            XCTAssertEqual(small.wikipedia?.id, id, language)
            let picked = small.picks.filter { $0.item.isWikipedia }
            XCTAssertEqual(picked.map(\.id), [id], "one Wikipedia, in \(language)")
            let big = recommend(1_000, languages: [language])
            XCTAssertEqual(big.picks.first { $0.item.isWikipedia }?.variant, "images", language)
        }
    }

    func testSpanishGetsItsSummariesWhenTextDoesntFit() {
        // 70 GB: 20 GB allowed. Spanish text (13 GB) doesn't fit after 8.7 GB, its summaries (4 GB) do.
        XCTAssertEqual(edition(recommend(70, languages: ["es-MX"])), "mini")
        XCTAssertEqual(edition(recommend(100, languages: ["es-MX"])), "text")
        XCTAssertEqual(edition(recommend(120, languages: ["es-MX"])), "images")
    }

    func testALanguageWithoutSummariesTakesTextWhereverItFits() {
        // Chinese has no summaries to fall back to, so text (14 GB) comes as soon as it fits where it
        // stands (75 GB: 25 GB allowed, 8.7 + 14), even though the guides then don't all fit.
        let zh = recommend(75, languages: ["zh-Hans-CN"])
        XCTAssertEqual(edition(zh), "text")
        XCTAssertFalse(ids(zh).contains("books"))
        // English at 75 GB has summaries, so it keeps room for the guides.
        XCTAssertEqual(edition(recommend(75)), "mini")
    }

    func testALanguageWithoutSummariesSkipsWikipediaRatherThanUseEnglish() {
        let r = recommend(70, languages: ["zh-Hans-CN"])
        XCTAssertTrue(r.wikipediaSkipped)
        XCTAssertFalse(r.picks.contains { $0.item.isWikipedia })
        XCTAssertEqual(edition(recommend(100, languages: ["zh-Hans-CN"])), "images")
    }

    func testEnglishOnlySourcesStayForOtherLanguages() {
        let r = recommend(1_000, languages: ["de-DE"])
        for id in ["kit", "wikimed", "qa", "books", "ifixit", "wikivoyage"] {
            XCTAssertTrue(ids(r).contains(id), id)
        }
        XCTAssertTrue(r.contents.map(\.title).contains("German Wikipedia (with images)"), "\(r.contents)")
    }

    // MARK: Maps

    func testRegionMapIsEssentialAndNeighboursComeLast() {
        let r = recommend(1_000)
        XCTAssertEqual(r.region?.id, "map-on")
        XCTAssertEqual(r.picks.first { $0.id == "map-on" }?.tier, .always)
        let nearby = r.picks.filter { $0.item.source == "pmtiles" && $0.tier == .large }.map(\.id)
        XCTAssertEqual(nearby, ["map-ny", "map-mi", "map-qc"], "nearest first, at most 3 here")
        for id in ["map-toronto", "map-north-america", "map-bc", "map-de", "map-fr"] {
            XCTAssertFalse(ids(r).contains(id), id)
        }
    }

    func testNeighboursStayOnTheContinent() {
        let r = recommend(1_000, languages: ["de-DE"], timeZone: "Europe/Berlin")
        XCTAssertEqual(r.region?.id, "map-de")
        XCTAssertEqual(r.picks.filter { $0.tier == .large && $0.item.source == "pmtiles" }.map(\.id), ["map-fr"])
    }

    func testRealCatalogTorontoGetsSouthernOntarioAndNearbyPacks() {
        let catalog = CatalogStore.bundled()
        let r = recommendReal(1_000, catalog: catalog)
        XCTAssertEqual(r.region?.id, "map-ontario")
        XCTAssertEqual(r.picks.first { $0.id == "map-ontario" }?.tier, .always)
        XCTAssertTrue(r.picks.contains { $0.id == "map-world" })
        let nearby = r.picks.filter { $0.item.source == "pmtiles" && $0.tier == .large }
        XCTAssertFalse(nearby.isEmpty)
        XCTAssertLessThanOrEqual(nearby.count, catalog.recommendedMaps?.nearbyLimit ?? 6)
        XCTAssertFalse(nearby.contains { $0.id == "map-toronto" }, "inside Southern Ontario")
        XCTAssertTrue(nearby.allSatisfy { $0.item.map?.region?.continent == "North America" })
    }

    // MARK: Determinism, pickers and downloads

    func testSameSignalsSamePicks() {
        for free in [60.0, 120, 300, 1_000] {
            let a = recommend(free)
            let b = recommend(free)
            XCTAssertEqual(ids(a), ids(b))
            XCTAssertEqual(a.picks.map(\.bytes), b.picks.map(\.bytes))
            XCTAssertEqual(a.selection, b.selection)
        }
    }

    func testPickersTotalAgreesWithTheSummary() {
        for free in [60.0, 80, 120, 130, 300, 1_000] {
            for installed: Set<String> in [[], ["books", "wikipedia:text", "map-on"], ["wikipedia:mini"]] {
                let r = recommend(free, installed: installed)
                let total = RecommendedLibrary.downloadBytes(of: r.selection, catalog: fake, modelBytes: r.modelBytes) { item, variant in
                    self.toDownload(item, variant, installed: installed)
                }
                XCTAssertEqual(total, r.totalDownloadBytes, "\(free) GB, \(installed)")
            }
        }
    }

    func testSelectionChecksExactlyThePicks() {
        XCTAssertEqual(recommend(80).selection.wikipediaKey, "mini", "Customize checks the summaries")
        let r = recommend(200)
        XCTAssertEqual(r.selection.language, "en")
        XCTAssertEqual(r.selection.wikipediaKey, "text")
        XCTAssertEqual(r.selection.extras, ["kit", "wikimed", "qa", "books", "ifixit", "wikivoyage"])
        XCTAssertEqual(r.selection.maps, ["map-world", "map-on", "map-ny", "map-mi", "map-qc"])
    }

    func testDownloadsRunInPriorityOrder() {
        let r = recommend(1_000)
        let downloads = RecommendedLibrary.downloads(for: r.selection, catalog: fake, region: r.region)
        XCTAssertEqual(downloads.map(\.id), r.picks.map(\.id))
        XCTAssertEqual(downloads.first { $0.id == "wikipedia" }?.variant, "images")
        // A pick added in Customize that has no rank goes last; Wikipedia keeps its place whatever the edition.
        var custom = r.selection
        custom.extras.insert("unranked")
        custom.wikipediaKey = "text"
        let order = RecommendedLibrary.downloads(for: custom, catalog: fake, region: r.region)
        XCTAssertEqual(order.last?.id, "unranked")
        XCTAssertEqual(order.firstIndex { $0.id == "wikipedia" }, 4)
        custom.wikipediaKey = "none"
        XCTAssertFalse(RecommendedLibrary.downloads(for: custom, catalog: fake, region: r.region).contains { $0.id == "wikipedia" })
    }

    func testContentsNameWhatsIncludedWithWhatItsFor() {
        let r = recommend(200)
        XCTAssertEqual(
            r.contents.map(\.title),
            [
                "small", "Appropriate technology", "WikiMed", "Wikipedia", "Practical Q&A", "Wikibooks", "iFixit repair guides",
                "Wikivoyage", "Maps",
            ])
        XCTAssertEqual(r.contents.first?.detail, RecommendedLibrary.modelDetail)
        XCTAssertEqual(r.contents.last?.detail, "The world, plus map-on and nearby regions")
        XCTAssertEqual(
            recommend(60, modelInstalled: true, installed: ["kit", "wikimed", "qa", "ifixit", "wikivoyage", "map-ny"]).contents.first?
                .title, "Appropriate technology")
        XCTAssertEqual(recommend(20).contents, [.init(title: "small", detail: RecommendedLibrary.modelDetail)])
        let titles80 = recommend(80).contents.map(\.title)
        XCTAssertEqual(Array(titles80.drop { $0 != "WikiMed" }.prefix(3)), ["WikiMed", "Wikipedia (summaries)", "Practical Q&A"], "\(titles80)")
        XCTAssertTrue(recommend(300).contents.map(\.title).contains("Wikipedia (with images)"))
        XCTAssertEqual(RecommendedLibrary.list(["a", "b"]), "a and b")
        XCTAssertEqual(RecommendedLibrary.about(bytes(52.69)), "53 GB")
        XCTAssertEqual(RecommendedLibrary.about(bytes(7.36)), "7.4 GB")
    }

    // MARK: The real catalog

    func testRealCatalogRanksWhatItShould() {
        let catalog = CatalogStore.bundled()
        XCTAssertEqual(catalog.library.first { $0.id == "wikimed" }?.recommended?.tier, .always)
        XCTAssertEqual(catalog.library.first { $0.id == "map-world" }?.recommended?.tier, .always)
        XCTAssertEqual(catalog.recommendedMaps?.region?.tier, .always)
        XCTAssertEqual(catalog.recommendedMaps?.nearby?.tier, .large)
        for wiki in ContentSuggestion.wikipedias(in: catalog) {
            XCTAssertEqual(wiki.recommended?.tier, .small, wiki.id)
            XCTAssertEqual(wiki.recommended?.upgrade?.tier, .large, wiki.id)
        }
        for free in [60.0, 120, 300, 1_000] {
            let r = recommendReal(free, catalog: catalog)
            XCTAssertFalse(r.insufficientSpace, "\(free) GB")
            XCTAssertGreaterThanOrEqual(r.freeBytes - r.totalDownloadBytes, RecommendedLibrary.keepFree, "\(free) GB")
            XCTAssertEqual(r.picks.map(\.tier), r.picks.map(\.tier).sorted(), "\(free) GB")
        }
        XCTAssertTrue(recommendReal(55, catalog: catalog).insufficientSpace)
    }

    /// Prints the picks for the real catalog at 60 GB, 120 GB, 130 GB, 160 GB, 300 GB and 1 TB, for a 16 GB and
    /// a 32 GB Mac in Toronto with English: `grep RECOMMENDED-TABLE` in the test log.
    func testPrintsTheTable() {
        let catalog = CatalogStore.bundled()
        for memory in [16, 32] {
            let model = CatalogStore.recommendedModel(forMemoryGB: memory, catalog: catalog)
            for free in [60.0, 120, 130, 160, 300, 1_000] {
                let r = RecommendedLibrary.choose(
                    catalog: catalog, model: model, modelInstalled: false, freeBytes: bytes(free), preferredLanguages: ["en-CA"],
                    timeZone: "America/Toronto", region: "CA"
                ) { item, variant in
                    RecommendedLibrary.bytes(of: item, variant: variant)
                }
                print("RECOMMENDED-TABLE \(memory) GB Mac · \(r.table.joined(separator: "\nRECOMMENDED-TABLE "))")
                XCTAssertFalse(r.table.isEmpty)
            }
        }
    }

    /// The real catalog, for a 16 GB Mac in Toronto with English.
    private func recommendReal(_ freeGB: Double, catalog: Catalog) -> RecommendedLibrary {
        recommendReal(freeBytes: bytes(freeGB), catalog: catalog)
    }

    private func recommendReal(freeBytes: Int64, catalog: Catalog) -> RecommendedLibrary {
        let model = CatalogStore.recommendedModel(forMemoryGB: 16, catalog: catalog)
        return RecommendedLibrary.choose(
            catalog: catalog, model: model, modelInstalled: false, freeBytes: freeBytes, preferredLanguages: ["en-CA"],
            timeZone: "America/Toronto", region: "CA"
        ) { item, variant in
            RecommendedLibrary.bytes(of: item, variant: variant)
        }
    }

    /// The ranked sources of the real catalog in the order they're meant to come, for a Mac in
    /// Toronto with English: maps near Southern Ontario come after all of them.
    private let realOrder = [
        "wikimed", "appropriate-technology", "map-world", "map-ontario", "wikipedia", "practical-qa", "wikibooks", "ifixit",
        "wikivoyage", "wikisource", "classic-books",
    ]

    private func assertRealOrder(_ r: RecommendedLibrary, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let ranked = r.picks.map(\.id).filter { realOrder.contains($0) }
        XCTAssertEqual(ranked, realOrder.filter { ranked.contains($0) }, label, file: file, line: line)
        let firstNearby = r.picks.firstIndex { $0.tier == .large } ?? r.picks.count
        XCTAssertTrue(r.picks.prefix(firstNearby).allSatisfy { realOrder.contains($0.id) }, label, file: file, line: line)
        XCTAssertGreaterThanOrEqual(r.freeBytes - r.totalDownloadBytes, RecommendedLibrary.keepFree, label, file: file, line: line)
        XCTAssertLessThanOrEqual(
            r.totalDownloadBytes, max(RecommendedLibrary.allowance(freeBytes: r.freeBytes), r.essentialBytes), label, file: file,
            line: line)
    }

    func testRealCatalogRanksTheKnowHowSources() {
        let catalog = CatalogStore.bundled()
        let ranks = Dictionary(uniqueKeysWithValues: catalog.library.compactMap { item in item.recommended.map { (item.id, $0.rank) } })
        XCTAssertEqual(ranks["appropriate-technology"]?.tier, .always)
        XCTAssertEqual(ranks["practical-qa"]?.tier, .small)
        let medium = ["wikibooks", "ifixit", "wikivoyage", "wikisource", "classic-books"]
        XCTAssertTrue(medium.allSatisfy { ranks[$0]?.tier == .medium })
        XCTAssertEqual(medium.compactMap { ranks[$0]?.order }, medium.compactMap { ranks[$0]?.order }.sorted())
        XCTAssertLessThan(ranks["wikimed"]!.order, ranks["appropriate-technology"]!.order)
        XCTAssertLessThan(ranks["appropriate-technology"]!.order, ranks["map-world"]!.order)
    }

    func testRealCatalog120GBGetsTheSummaries() {
        let r = recommendReal(120, catalog: CatalogStore.bundled())
        assertRealOrder(r, "120 GB")
        XCTAssertEqual(edition(r), "mini", "English text (53 GB) doesn't fit in half of 120 GB with the essentials")
        XCTAssertFalse(r.wikipediaSkipped)
        for id in ["wikimed", "appropriate-technology", "map-world", "map-ontario", "practical-qa"] {
            XCTAssertTrue(r.picks.contains { $0.id == id }, id)
        }
        XCTAssertLessThanOrEqual(r.totalDownloadBytes, 60 * gb)
    }

    func testRealCatalogSummariesKeepRoomForEveryGuideUntilTextFitsWithThem() {
        for free in [120.0, 130, 160] {
            let r = recommendReal(free, catalog: CatalogStore.bundled())
            assertRealOrder(r, "\(free) GB")
            XCTAssertEqual(edition(r), "mini", "\(free) GB")
            XCTAssertEqual(r.picks.filter { realOrder.contains($0.id) }.map(\.id), realOrder, "every guide, \(free) GB")
            XCTAssertLessThanOrEqual(r.totalDownloadBytes, RecommendedLibrary.allowance(freeBytes: r.freeBytes))
        }
    }

    func testRealCatalogTextTakesOverFromTheSummariesWhereItFits() throws {
        let catalog = CatalogStore.bundled()
        let text = try XCTUnwrap(catalog.library.first { $0.id == "wikipedia" }?.chooseOne?["text"]).bytes
        // Text comes when half the free space holds it with everything ranked before the LARGE tier.
        let guides = catalog.library.filter { item in
            guard let rank = item.recommended, !item.isWikipedia else { return false }
            return rank.tier == .small || rank.tier == .medium
        }
        let beforeLarge = recommendReal(1_000, catalog: catalog).essentialBytes + guides.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let threshold = 2 * (beforeLarge + text)
        for (free, expected) in [(threshold - 5 * gb, "mini"), (threshold - 1, "mini"), (threshold, "text"), (threshold + 5 * gb, "text")] {
            let r = recommendReal(freeBytes: free, catalog: catalog)
            XCTAssertEqual(edition(r), expected, Format.bytes(free))
            assertRealOrder(r, Format.bytes(free))
            XCTAssertEqual(r.picks.filter { realOrder.contains($0.id) }.map(\.id), realOrder, "every guide, \(Format.bytes(free))")
        }
    }

    func testRealCatalog300GB() {
        let r = recommendReal(300, catalog: CatalogStore.bundled())
        assertRealOrder(r, "300 GB")
        XCTAssertEqual(edition(r), "text")
        XCTAssertEqual(r.picks.filter { realOrder.contains($0.id) }.map(\.id), realOrder, "everything ranked fits")
        XCTAssertLessThanOrEqual(r.totalDownloadBytes, 150 * gb)
    }

    func testRealCatalog1TB() {
        let r = recommendReal(1_000, catalog: CatalogStore.bundled())
        assertRealOrder(r, "1 TB")
        XCTAssertEqual(r.picks.filter { realOrder.contains($0.id) }.map(\.id), realOrder, "everything ranked fits")
        XCTAssertEqual(edition(r), "images")
        XCTAssertFalse(r.picks.filter { $0.tier == .large }.isEmpty, "and maps near Southern Ontario")
    }

    func testRealCatalog60GBKeepsTheFloor() {
        let r = recommendReal(60, catalog: CatalogStore.bundled())
        assertRealOrder(r, "60 GB")
        XCTAssertFalse(r.insufficientSpace)
        XCTAssertTrue(r.wikipediaSkipped)
        XCTAssertEqual(Array(r.picks.prefix(4).map(\.id)), ["wikimed", "appropriate-technology", "map-world", "map-ontario"])
    }

    func testRealCatalogWikipediaEditions() {
        let wikipedias = ContentSuggestion.wikipedias(in: CatalogStore.bundled())
        for wiki in wikipedias {
            let editions = RecommendedLibrary.editions(of: wiki)
            XCTAssertEqual(editions.filter { $0 != "mini" }, ["text", "images"], wiki.id)
            if let mini = wiki.chooseOne?["mini"] {
                XCTAssertEqual(mini.flavour, "mini", wiki.id)
                XCTAssertEqual(editions.first, "mini", "the summaries are the smallest edition of \(wiki.id)")
            }
        }
        // Kiwix publishes no summaries for these.
        XCTAssertEqual(Set(wikipedias.filter { $0.chooseOne?["mini"] == nil }.map(\.wikipediaLanguage)), ["bn", "sw"])
    }

    // MARK: Earlier editions and items made of several files

    func testRemainingBytesCountEarlierEditionsAndMissingMembers() throws {
        let catalog = CatalogStore.bundled()
        let wikimed = try XCTUnwrap(catalog.library.first { $0.id == "wikimed" })
        let mini = try XCTUnwrap(wikimed.earlier?.first)
        XCTAssertEqual(RecommendedLibrary.remainingBytes(of: wikimed, variant: nil) { _ in false }, wikimed.bytes)
        XCTAssertEqual(RecommendedLibrary.remainingBytes(of: wikimed, variant: nil) { $0 == mini }, 0, "the mini edition counts")

        let qa = try XCTUnwrap(catalog.library.first { $0.id == "practical-qa" })
        let members = try XCTUnwrap(qa.members)
        XCTAssertEqual(RecommendedLibrary.remainingBytes(of: qa, variant: nil) { _ in false }, qa.bytes)
        XCTAssertEqual(RecommendedLibrary.remainingBytes(of: qa, variant: nil) { $0 == members[0] }, (qa.bytes ?? 0) - members[0].bytes)
        XCTAssertEqual(RecommendedLibrary.remainingBytes(of: qa, variant: nil) { _ in true }, 0)

        let wiki = try XCTUnwrap(catalog.library.first { $0.id == "wikipedia" })
        let text = try XCTUnwrap(wiki.chooseOne?["text"])
        XCTAssertEqual(RecommendedLibrary.remainingBytes(of: wiki, variant: "images") { $0 == text }, wiki.chooseOne?["images"]?.bytes)
        XCTAssertEqual(RecommendedLibrary.remainingBytes(of: wiki, variant: "text") { $0 == text }, 0)
    }

    func testAPartlyDownloadedItemCostsOnlyWhatsMissing() throws {
        let catalog = CatalogStore.bundled()
        let qa = try XCTUnwrap(catalog.library.first { $0.id == "practical-qa" })
        let first = try XCTUnwrap(qa.members?.first)
        let model = CatalogStore.recommendedModel(forMemoryGB: 16, catalog: catalog)
        let r = RecommendedLibrary.choose(
            catalog: catalog, model: model, modelInstalled: false, freeBytes: 120 * gb, preferredLanguages: ["en-CA"],
            timeZone: "America/Toronto", region: "CA"
        ) { item, variant in
            RecommendedLibrary.remainingBytes(of: item, variant: variant) { $0 == first }
        }
        XCTAssertEqual(r.picks.first { $0.id == "practical-qa" }?.bytes, (qa.bytes ?? 0) - first.bytes)
    }
}

/// Onboarding's downloads run one at a time, in order, across launches.
final class LibraryQueueTests: XCTestCase {
    private typealias Entry = LibraryQueue.Entry

    func testRunsInOrderOneAtATime() {
        var queue = LibraryQueue(entries: [Entry(id: "model"), Entry(id: "wikimed"), Entry(id: "wikipedia", variant: "text")])
        var done: Set<String> = []
        var going: Set<String> = []
        func next() -> LibraryQueue.Step { queue.next(isDone: { done.contains($0.id) }, isUnfinished: { going.contains($0.id) }) }

        XCTAssertEqual(next(), .start(Entry(id: "model")))
        going.insert("model")
        XCTAssertEqual(next(), .wait, "the model is still going")
        going.remove("model")
        XCTAssertEqual(next(), .wait, "started this run and not reported ended yet")
        done.insert("model")
        queue.remove("model")
        XCTAssertEqual(next(), .start(Entry(id: "wikimed")))
        // Failed: it leaves the queue all the same, and the next one starts.
        queue.remove("wikimed")
        XCTAssertEqual(next(), .start(Entry(id: "wikipedia", variant: "text")))
        queue.remove("wikipedia")
        XCTAssertEqual(next(), .done)
        XCTAssertTrue(queue.isEmpty)
    }

    func testSkipsWhatsAlreadyHere() {
        var queue = LibraryQueue(entries: [Entry(id: "a"), Entry(id: "b"), Entry(id: "c")])
        XCTAssertEqual(queue.next(isDone: { $0.id != "c" }, isUnfinished: { _ in false }), .start(Entry(id: "c")))
        XCTAssertEqual(queue.entries, [Entry(id: "c")])
    }

    func testWaitsForTheDownloadRestoredAfterARelaunch() {
        var queue = LibraryQueue(entries: [Entry(id: "a"), Entry(id: "b")])
        XCTAssertEqual(queue.next(isDone: { _ in false }, isUnfinished: { $0.id == "a" }), .wait)
        XCTAssertEqual(queue.entries.map(\.id), ["a", "b"])
    }

    func testCancellingDropsAnEntryAnywhere() {
        var queue = LibraryQueue(entries: [Entry(id: "a"), Entry(id: "b"), Entry(id: "c")])
        _ = queue.next(isDone: { _ in false }, isUnfinished: { _ in false })
        queue.remove("b")
        XCTAssertEqual(queue.entries.map(\.id), ["a", "c"])
        queue.remove("a")
        XCTAssertEqual(queue.next(isDone: { _ in false }, isUnfinished: { _ in false }), .start(Entry(id: "c")))
    }

    func testDuplicatesKeepTheFirst() {
        let queue = LibraryQueue(entries: [Entry(id: "a"), Entry(id: "b"), Entry(id: "a", variant: "x")])
        XCTAssertEqual(queue.entries, [Entry(id: "a"), Entry(id: "b")])
    }

    func testPendingDownloadsSurviveARelaunch() throws {
        var prefs = AppPreferences()
        prefs.pendingLibrary = [Entry(id: "wikimed"), Entry(id: "wikipedia-de", variant: "images")]
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
        XCTAssertEqual(decoded.pendingLibrary, prefs.pendingLibrary)
        XCTAssertEqual(LibraryQueue(entries: decoded.pendingLibrary ?? []).entries.map(\.id), ["wikimed", "wikipedia-de"])
    }

    func testPreferencesFromBeforeTheQueueStillLoad() throws {
        let old = Data(#"{"onboardingComplete":true,"wikipediaChoice":"text","autoUpdateLibrary":true,"useTestWikipedia":false}"#.utf8)
        let prefs = try JSONDecoder().decode(AppPreferences.self, from: old)
        XCTAssertNil(prefs.pendingLibrary)
        XCTAssertTrue(prefs.onboardingComplete)
    }
}
