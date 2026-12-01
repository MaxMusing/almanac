import XCTest

@testable import Almanac

/// Search recall for the model's conversational queries: the article a question is about
/// ("Burn" for "first aid for burns") has to be found, and ranked first.
final class LibrarySearchTests: XCTestCase {
    func testQueryWordsKeepTheTopicAsWritten() {
        XCTAssertEqual(LibraryQuery.words("how to do CPR on an adult steps"), ["CPR", "adult", "steps"])
        XCTAssertEqual(LibraryQuery.words("Parkinson's disease"), ["Parkinson's", "disease"])
        XCTAssertEqual(LibraryQuery.tokens("Georgia on my mind?"), ["Georgia", "on", "my", "mind"])
    }

    func testKeyWordsDropFramingWords() {
        func key(_ query: String) -> [String] { LibraryQuery.keyWords(LibraryQuery.words(query)) }
        XCTAssertEqual(key("first aid for burns"), ["burns"])
        XCTAssertEqual(key("how to do CPR on an adult steps"), ["CPR"])
        XCTAssertEqual(key("how to stop bleeding"), ["bleeding"])
        XCTAssertEqual(key("water purification methods emergency"), ["water", "purification"])
        // Only filler: it is the topic then.
        XCTAssertEqual(key("first aid"), ["first", "aid"])
    }

    func testPhrasesAreRunsThatCouldBeTitles() {
        XCTAssertEqual(
            LibraryQuery.phrases(LibraryQuery.tokens("treat sprained ankle")),
            ["treat sprained ankle", "treat sprained", "sprained ankle"])
        let choking = LibraryQuery.phrases(LibraryQuery.tokens("choking first aid"))
        XCTAssertFalse(choking.contains("first aid"), "\(choking)")
        XCTAssertTrue(LibraryQuery.phrases(LibraryQuery.tokens("Georgia on my mind")).contains("Georgia on my mind"))
        // Stop words never start or end a run.
        XCTAssertFalse(LibraryQuery.phrases(LibraryQuery.tokens("when did World War II end")).contains { $0.hasPrefix("when") })
        XCTAssertTrue(LibraryQuery.phrases(LibraryQuery.tokens("when did World War II end")).contains("World War II"))
        XCTAssertEqual(LibraryQuery.weight(ofName: "Georgia on my mind"), 2)
    }

    func testNameVariantsCoverCaseAndPlurals() {
        let burns = LibraryQuery.nameVariants("burns")
        XCTAssertEqual(burns.first, "Burns")
        XCTAssertTrue(burns.contains("Burn"), "\(burns)")
        XCTAssertTrue(LibraryQuery.nameVariants("cpr").contains("CPR"))
        XCTAssertTrue(LibraryQuery.nameVariants("world war II").contains("World_War_II"))
        XCTAssertTrue(LibraryQuery.nameVariants("Heat Stroke").contains("Heat_stroke"))
        XCTAssertTrue(LibraryQuery.nameVariants("sprained ankles").contains("Sprained_ankle"))
        XCTAssertEqual(LibraryQuery.singular("injuries"), "injury")
        XCTAssertEqual(LibraryQuery.singular("illness"), "illness")
        XCTAssertEqual(LibraryQuery.singular("emus"), "emu")
        XCTAssertEqual(LibraryQuery.singular("CPR"), "CPR")
    }

    func testRarestKeyWordIsTheTopic() {
        let counts = ["cpr": 72, "adult": 2275, "2025": 3, "typo": 0]
        XCTAssertEqual(LibraryQuery.rarest(["adult", "CPR", "2025", "typo"], counts: counts), "CPR")
        XCTAssertNil(LibraryQuery.rarest(["typo"], counts: counts))
    }

    func testEveryKeyWordCanNameTheTopic() {
        // "heavy" is rarer than "bleeding" in WikiMed but has no article: the next word is tried.
        let words = LibraryQuery.words("stop heavy bleeding from cut first aid")
        let key = LibraryQuery.keyWords(words)
        XCTAssertEqual(key, ["bleeding", "cut"])
        XCTAssertEqual(LibraryQuery.topics(key, counts: ["bleeding": 791, "cut": 612]), ["cut", "bleeding"])
        let tokens = LibraryQuery.tokens("stop heavy bleeding from cut first aid")
        XCTAssertEqual(
            LibraryQuery.fallbacks(tokens: tokens, keyWords: key, counts: ["bleeding": 791, "cut": 612]), ["bleeding cut", "cut"])
        // A far commoner word is context, not the topic.
        XCTAssertEqual(LibraryQuery.topics(["water", "purification"], counts: ["water": 3297, "purification": 43]), ["purification"])
        // Numerals and two-letter words never name a topic alone ("II" found a village called Ii).
        XCTAssertEqual(LibraryQuery.topics(["World", "War", "II"], counts: ["world": 900, "war": 800, "ii": 50]), ["War", "World"])
        XCTAssertTrue(LibraryQuery.isRomanNumeral("XIV"))
        XCTAssertFalse(LibraryQuery.isRomanNumeral("Mix"))
        // Without a full-text index nothing is counted, and every key word is tried in order.
        XCTAssertEqual(LibraryQuery.topics(["burns"], counts: ["burns": 0]), ["burns"])
    }

    func testKeyWordsAreCountedAndTriedSingular() {
        let index = ["emu": 20, "eat": 82, "cpr": 72]
        let (words, counts) = LibraryQuery.counted(["emus", "eat", "2025"]) { index[$0.lowercased(), default: 0] }
        XCTAssertEqual(words, ["emu", "eat", "2025"])
        XCTAssertEqual(counts, ["emu": 20, "eat": 82, "2025": 0])
        XCTAssertEqual(LibraryQuery.rarest(words, counts: counts), "emu")
    }

    func testFallbacksLoosenTheQuery() {
        func fallbacks(_ query: String, _ counts: [String: Int]) -> [String] {
            LibraryQuery.fallbacks(
                tokens: LibraryQuery.tokens(query), keyWords: LibraryQuery.keyWords(LibraryQuery.words(query)), counts: counts)
        }
        XCTAssertEqual(
            fallbacks("water purification methods emergency", ["water": 3297, "purification": 43]),
            ["water purification", "purification"])
        // libzim keeps stop words, so a query of only key words still differs from the whole one.
        XCTAssertEqual(fallbacks("what do emus eat", ["emus": 12, "eat": 900]), ["emus eat", "emus"])
        // Years the archive doesn't have would make every looser query fail too.
        XCTAssertEqual(fallbacks("CPR guidelines for adults 2020 2025", ["cpr": 72, "2020": 40]), ["CPR"])
        // A query that is already its one key word has nothing to loosen.
        XCTAssertEqual(fallbacks("emu", ["emu": 12]), [])
    }

    func testMergeGivesEveryArchiveAFairShare() {
        func hit(_ archive: String, _ title: String, _ score: Float, named: Int = 0) -> LibrarySearchHit {
            LibrarySearchHit(archiveID: archive, title: title, path: title, snippet: nil, score: score, nameWords: named)
        }
        let repairs = (1...6).map { hit("ifixit", "Guide \($0)", 0.99) }
        let medicine = [hit("wikimed", "Burn", 1, named: 1), hit("wikimed", "First aid kit", 0.4)]
        let merged = LibraryQuery.merge([repairs, medicine], limit: 4)
        XCTAssertEqual(merged.map(\.title), ["Burn", "Guide 1", "Guide 2", "First aid kit"])
        XCTAssertEqual(LibraryQuery.merge([repairs, medicine], limit: 20).count, 8)
    }

    func testArticlesTheQueryNamesRankFirst() {
        func hit(_ title: String, named: Int = 0) -> (hit: LibrarySearchHit, opening: String) {
            (LibrarySearchHit(archiveID: "a", title: title, path: title, snippet: nil, score: 0.5, nameWords: named), "")
        }
        let cpr = Set(TextMatch.terms("how to do CPR on an adult steps"))
        XCTAssertEqual(LibrarySearchTool.rank([hit("Cough CPR"), hit("Cardiopulmonary resuscitation", named: 1)], query: cpr), [1, 0])
        let ankle = Set(TextMatch.terms("treat sprained ankle"))
        XCTAssertEqual(
            LibrarySearchTool.rank([hit("Ankle brace"), hit("Sprain", named: 1), hit("Sprained ankle", named: 2)], query: ankle),
            [2, 1, 0])
    }

    func testTheTopicArticleIsRelevantToAWordyQuery() {
        func relevant(_ title: String, _ opening: String, _ query: String) -> Bool {
            LibrarySearchTool.isRelevant(title, opening: opening, to: Set(TextMatch.terms(query)))
        }
        XCTAssertTrue(relevant("Burn", "A burn is an injury to skin, or other tissues, caused by heat.", "first aid for burns"))
        XCTAssertTrue(relevant("Choking", "Choking is the mechanical obstruction of the flow of air.", "choking first aid"))
    }

    func testStubPagesAreSkippedAndTheFullerCopyOfATitleIsKept() {
        let footer = "This page is based on a Wikivoyage article, available under Creative Commons licenses."
        XCTAssertLessThan(PassagePicker.substance("Heat stroke\n" + footer), LibrarySearchTool.minSubstance)
        let article = String(repeating: "Heat stroke is a severe heat illness with a body temperature above 40 °C. ", count: 4)
        XCTAssertGreaterThanOrEqual(PassagePicker.substance(article), LibrarySearchTool.minSubstance)

        func hit(_ archive: String, _ title: String) -> LibrarySearchHit {
            LibrarySearchHit(archiveID: archive, title: title, path: title, snippet: nil, score: 0.5)
        }
        let kept = LibrarySearchTool.onePerTitle([
            (hit("wikivoyage", "Heat stroke"), "Heat stroke"), (hit("wikimed", "Heat illness"), article),
            (hit("wikimed", "Heat stroke"), article),
        ])
        XCTAssertEqual(kept.map(\.hit.archiveID), ["wikimed", "wikimed"])
        XCTAssertEqual(kept.map(\.hit.title), ["Heat stroke", "Heat illness"])
    }

    func testWhenQuestionsGetTheDatedSentence() {
        XCTAssertTrue(PassagePicker.asksWhen(["when did World War II end"]))
        XCTAssertFalse(PassagePicker.asksWhen(["World War II causes"]))
        let text = """
            World War II was a global conflict fought by the Allies and the Axis powers across many continents.
            The war in Europe was long. Battles raged across the continent for years and years. Armies of the world war moved east and west. The war in Europe ended with the surrender of Germany on 8 May 1945, and Japan surrendered in August 1945.
            """
        let passage = PassagePicker.pick(text, queries: ["when did World War II end"], budget: 300, leadBudget: 100, window: 160)
        XCTAssertTrue(passage.contains("1945"), passage)
    }

    func testReadingKeepsMoreOfALongParagraph() {
        let text = """
            A burn is an injury to skin, or other tissues, caused by heat, electricity, chemicals, friction, or radiation.
            Burns are generally preventable. Treatment depends on the severity of the burn. Superficial burns may be managed with little more than simple pain medication, while major burns may require prolonged treatment in specialized burn centers. Cooling with tap water may help pain and decrease damage; however, prolonged cooling may result in low body temperature.
            """
        let queries = ["first aid for burn", "how to treat burns at home", "Burn"]
        let short = PassagePicker.pick(text, queries: queries, budget: 2000, leadBudget: 120)
        let long = PassagePicker.pick(text, queries: queries, budget: 2000, leadBudget: 120, window: 700)
        XCTAssertFalse(short.contains("Cooling with tap water"), short)
        XCTAssertTrue(long.contains("Cooling with tap water"), long)
    }

    func testCategoryPagesAreNotArticles() {
        XCTAssertFalse(LibraryService.isArticle(title: "World War II", path: "Category:World_War_II"))
        XCTAssertTrue(LibraryService.isArticle(title: "World War II", path: "World_War_II"))
    }

    func testFixtureFindsArticlesByName() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appendingPathComponent("fixtures/wikipedia_en_ray-charles_mini.zim")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: fixture.path), "fixture missing")
        try AlmanacZimLibrary.shared().openPath(fixture.path, archiveID: "ray-recall")
        let archive = try XCTUnwrap(AlmanacZimLibrary.shared().archive(withID: "ray-recall"))
        // A redirect leads to the article itself.
        XCTAssertEqual(archive.article(named: "Georgia_On_My_Mind")?.path, "Georgia_on_My_Mind")
        XCTAssertNil(archive.article(named: "No_such_article_here"))
        XCTAssertGreaterThan(archive.estimatedMatches("Charles"), 0)

        let reader = LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: ["ray-recall"])
        let hits = reader.find("how did Ray Charles go blind", limit: 6)
        XCTAssertEqual(hits.first?.title, "Ray Charles")
        XCTAssertEqual(hits.first?.nameWords, 2)
        XCTAssertEqual(reader.find("georgia on my mind", limit: 6).first?.title, "Georgia on My Mind")
    }
}
