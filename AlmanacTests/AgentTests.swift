import XCTest

@testable import Almanac

@MainActor
final class AgentTests: XCTestCase {
    private func ledger() -> SourceLedger {
        var l = SourceLedger()
        l.add(
            archiveID: "w", path: "Solar_eclipse", title: "Solar eclipse",
            passage:
                "A solar eclipse occurs when the Moon passes between Earth and the Sun, obscuring the Sun. Total solar eclipses happen somewhere on Earth about every 18 months."
        )
        l.add(
            archiveID: "w", path: "Emu", title: "Emu",
            passage:
                "The emu is a large flightless bird endemic to Australia. Emus eat plants and insects, and can sprint at 50 km/h.")
        l.add(
            archiveID: "w", path: "Frog", title: "Frog",
            passage: "Frogs are a diverse group of short-bodied, tailless amphibians that live in wet places.")
        return l
    }

    // MARK: Citations

    func testChipsOnlyForCitedSourcesInFirstCitedOrder() {
        let answer = """
            Emus can sprint at 50 km/h [2]. A solar eclipse happens when the Moon passes between Earth and the Sun [1][1].
            Total eclipses happen about every 18 months [1]. Some animals are odd [7].
            """
        let r = CitationResolver.resolve(answer, ledger: ledger(), check: SupportCheck(sources: ledger().sources))
        XCTAssertEqual(r.citations.map(\.title), ["Emu", "Solar eclipse"])
        XCTAssertEqual(r.citations.map(\.index), [1, 2])
        XCTAssertEqual(
            r.text,
            """
            Emus can sprint at 50 km/h [1]. A solar eclipse happens when the Moon passes between Earth and the Sun [2].
            Total eclipses happen about every 18 months [2]. Some animals are odd.
            """)
        XCTAssertTrue(r.dropped.contains("[7] unknown id"))
    }

    func testUnsupportedCitationIsDropped() {
        for useEmbedding in [false, true] {
            let l = ledger()
            let answer = "Emus can sprint at 50 km/h [3]. The Moon passes between Earth and the Sun during an eclipse [1]."
            let r = CitationResolver.resolve(answer, ledger: l, check: SupportCheck(sources: l.sources, useEmbedding: useEmbedding))
            XCTAssertEqual(r.citations.map(\.title), ["Solar eclipse"], "embedding: \(useEmbedding)")
            XCTAssertTrue(r.text.hasPrefix("Emus can sprint at 50 km/h. The Moon"), r.text)
            XCTAssertEqual(r.dropped.count, 1)
        }
    }

    func testCitationWithAYearTheSourceLacksIsDropped() {
        var l = SourceLedger()
        _ = l.add(
            archiveID: "w", path: "Bob_Dylan", title: "Bob Dylan",
            passage: "Bob Dylan was awarded the 2016 Nobel Prize in Literature for new poetic expressions.")
        let check = SupportCheck(sources: l.sources, useEmbedding: false)
        let wrong = CitationResolver.resolve("The 2022 Nobel Prize in Literature went to Bob Dylan [1].", ledger: l, check: check)
        XCTAssertTrue(wrong.citations.isEmpty)
        XCTAssertEqual(wrong.checks.first?.verdict.missingNumbers, ["2022"])
        let right = CitationResolver.resolve("Bob Dylan won the 2016 Nobel Prize in Literature [1].", ledger: l, check: check)
        XCTAssertEqual(right.citations.map(\.title), ["Bob Dylan"])
        // The rest of a misread source's citations go with it.
        let mixed = CitationResolver.resolve(
            "The 2022 prize went to Bob Dylan [1]. It was for new poetic expressions [1].", ledger: l, check: check)
        XCTAssertTrue(mixed.citations.isEmpty)
        XCTAssertEqual(mixed.text, "The 2022 prize went to Bob Dylan. It was for new poetic expressions.")
        // Nor does the fallback for answers without citations bring a misread source back.
        let laundered = CitationResolver.resolve(
            "The 2022 prize went to Bob Dylan [1]. Bob Dylan was awarded the Nobel Prize in Literature for new poetic expressions.",
            ledger: l, check: check)
        XCTAssertTrue(laundered.citations.isEmpty, laundered.text)
    }

    func testSourcesCitedTogetherShareTheSentencesFigures() {
        var l = SourceLedger()
        _ = l.add(archiveID: "w", path: "George_III", title: "George III", passage: "George III became king on 25 October 1760.")
        _ = l.add(
            archiveID: "w", path: "Declaration", title: "Declaration of Independence",
            passage: "The Declaration of Independence was adopted on July 4, 1776.")
        let r = CitationResolver.resolve(
            "George III became king in October 1760, and the Declaration of Independence was adopted on July 4, 1776 [1][2].",
            ledger: l, check: SupportCheck(sources: l.sources, useEmbedding: false))
        XCTAssertTrue(r.checks.allSatisfy { $0.verdict.missingNumbers.isEmpty }, "\(r.dropped)")
        XCTAssertFalse(r.citations.isEmpty)
    }

    private func burnLedger() -> SourceLedger {
        var l = SourceLedger()
        _ = l.add(
            archiveID: "m", path: "Burn", title: "Burn",
            passage:
                "A burn is an injury to skin caused by heat. Cooling with tap water may help pain and decrease damage; however, prolonged cooling may result in low body temperature. Partial-thickness burns may require cleaning with soap and water, followed by dressings."
        )
        return l
    }

    func testMarkerOnAListLeadInMovesToTheItemsItsSourceSupports() {
        let l = burnLedger()
        let answer = """
            Do these things right away [1]:

            1. **Cool the burn:** Cool it with tap water to help the pain.
            2. **Pop the blisters:** Use a sterile needle on Tuesday mornings.
            3. Cover it with dressings after cleaning with soap and water.

            See a doctor if it is large.
            """
        let r = CitationResolver.resolve(answer, ledger: l, check: SupportCheck(sources: l.sources, useEmbedding: false))
        XCTAssertEqual(r.citations.map(\.title), ["Burn"])
        XCTAssertEqual(
            r.text,
            """
            Do these things right away:

            1. **Cool the burn:** Cool it with tap water to help the pain [1].
            2. **Pop the blisters:** Use a sterile needle on Tuesday mornings.
            3. Cover it with dressings after cleaning with soap and water [1].

            See a doctor if it is large.
            """)
        XCTAssertTrue(r.dropped.isEmpty, "\(r.dropped)")
    }

    func testListLeadInWithNoSupportedItemIsStillDropped() {
        let l = burnLedger()
        let answer = "**Do these things right away [1]:**\n- Sing loudly to the frogs at night\n- Headache"
        let r = CitationResolver.resolve(answer, ledger: l, check: SupportCheck(sources: l.sources, useEmbedding: false))
        XCTAssertTrue(r.citations.isEmpty)
        XCTAssertEqual(r.text, "**Do these things right away:**\n- Sing loudly to the frogs at night\n- Headache")
        XCTAssertEqual(r.dropped.count, 1)
    }

    func testListLeadInsAndTheirItems() {
        func leadIn(_ line: String) -> Bool { CitationResolver.isLeadIn(CitationResolver.markers(in: line)[0], in: line) }
        XCTAssertTrue(leadIn("Here are the standard first aid steps for treating a minor burn [1]:"))
        XCTAssertTrue(leadIn("**Major symptoms include [1]:**"))
        XCTAssertTrue(leadIn("Symptoms include: [1]"))
        XCTAssertFalse(leadIn("It was signed in 1965 [2]."))
        XCTAssertFalse(leadIn("Steps [1]: first, cool it."))
        let lines = ["Intro [1]:", "- One", "", "- Two", "  more about two", "Prose again.", "- Not this one"]
        XCTAssertEqual(CitationResolver.listItems(after: 0, in: lines), [1, 3, 4])
    }

    func testThousandsSeparatorsKeepNumbersWhole() {
        let terms = TextMatch.terms("Above 6,500 feet (2,000 meters), 1,114,000 people; 1,2345 and 3\u{202F}000")
        XCTAssertTrue(["6500", "2000", "1114000", "3000"].allSatisfy(terms.contains), "\(terms)")
        var l = SourceLedger()
        _ = l.add(archiveID: "m", path: "Water", title: "Water", passage: "Boil water for one minute to kill organisms in it.")
        let r = CitationResolver.resolve(
            "Above 6,500 feet (2,000 meters), boil the water for three minutes [1].", ledger: l,
            check: SupportCheck(sources: l.sources, useEmbedding: false))
        XCTAssertEqual(r.checks.first?.verdict.missingNumbers, ["2000", "6500"])
    }

    private func heatStrokeLedger() -> SourceLedger {
        var l = SourceLedger()
        _ = l.add(
            archiveID: "m", path: "Heat_stroke", title: "Heat stroke",
            passage:
                "Heat stroke is a severe heat illness that results in a body temperature greater than 40.0 °C (104.0 °F). Treatment is by rapid physical cooling of the body and supportive care. Recommended methods include spraying the person with water and using a fan, putting the person in ice water, or giving cold intravenous fluids."
        )
        return l
    }

    func testASourceMostlyCitedRightSurvivesOneWrongFigure() {
        let l = heatStrokeLedger()
        let answer = """
            - Call 911 right away [1].
            - Spray the person with water and use a fan [1].
            - Put the person in ice water [1].
            - Cool the body rapidly [1].
            """
        let r = CitationResolver.resolve(answer, ledger: l, check: SupportCheck(sources: l.sources, useEmbedding: false))
        XCTAssertEqual(r.citations.map(\.title), ["Heat stroke"])
        XCTAssertEqual(
            r.text,
            """
            - Call 911 right away.
            - Spray the person with water and use a fan [1].
            - Put the person in ice water [1].
            - Cool the body rapidly [1].
            """)
        XCTAssertEqual(r.dropped, ["[1] Heat stroke: unsupported (overlap 0.00, source lacks 911)"])
    }

    func testAnswerWithoutMarkersIsCitedWhereASourceClearlySupportsIt() {
        var l = SourceLedger()
        _ = l.add(archiveID: "m", path: "Frog", title: "Frog", passage: "Frogs are tailless amphibians that live in wet places.")
        let passage = "Most sprained ankles heal with rest, ice, compression and elevation within a few weeks."
        _ = l.add(archiveID: "m", path: "Sprained_ankle", title: "Sprained ankle", passage: passage)
        // Read as well, so it's tried first.
        _ = l.add(archiveID: "m", path: "Sprained_ankle", title: "Sprained ankle", passage: "Ankle sprains are common in sports.")
        let answer = """
            ### Rest, ice, compression and elevation
            **What to do:**
            - Most sprained ankles heal within a few weeks with rest, ice, compression and elevation.
            - Sing to your ankle every night before going to bed.
            - Ice it.
            """
        let r = CitationResolver.resolve(answer, ledger: l, check: SupportCheck(sources: l.sources, useEmbedding: false))
        XCTAssertEqual(r.citations.map(\.title), ["Sprained ankle"])
        XCTAssertEqual(
            r.text,
            """
            ### Rest, ice, compression and elevation
            **What to do:**
            - Most sprained ankles heal within a few weeks with rest, ice, compression and elevation [1].
            - Sing to your ankle every night before going to bed.
            - Ice it.
            """)
        XCTAssertEqual(r.added.count, 1)
    }

    func testNoMarkersAreAddedToAnAnswerFromGeneralKnowledge() {
        var l = SourceLedger()
        _ = l.add(
            archiveID: "m", path: "Sprained_ankle", title: "Sprained ankle",
            passage: "Most sprained ankles heal with rest, ice, compression and elevation within a few weeks.")
        let check = SupportCheck(sources: l.sources, useEmbedding: false)
        let lacking = "The Library doesn't cover this. Most sprained ankles heal within a few weeks with rest, ice, compression and elevation."
        XCTAssertTrue(CitationResolver.resolve(lacking, ledger: l, check: check).citations.isEmpty)
        let unrelated = "Frogs are tailless amphibians that live in wet places near ponds and rivers."
        XCTAssertTrue(CitationResolver.resolve(unrelated, ledger: l, check: check).citations.isEmpty)
        XCTAssertTrue(CitationResolver.saysLibraryLacks("I couldn't find this in the Library results, so from general knowledge:"))
        XCTAssertFalse(CitationResolver.saysLibraryLacks("Burns are injuries to the skin caused by heat."))
    }

    func testClaimStartsAfterAnEarlierMarkerAndComma() {
        let line = "It was ratified in December 1865 [1], and the act was signed in 1965 [2]."
        let m = CitationResolver.markers(in: line)[1]
        XCTAssertEqual(CitationResolver.claim(for: m, in: line), "and the act was signed in 1965")
    }

    func testEvidenceIsTheSupportingSentence() {
        let l = ledger()
        let r = CitationResolver.resolve(
            "They happen about every 18 months somewhere on Earth [1].", ledger: l, check: SupportCheck(sources: l.sources))
        XCTAssertEqual(r.citations.first?.snippet, "Total solar eclipses happen somewhere on Earth about every 18 months.")
    }

    func testNoMarkersMeansNoChips() {
        let l = ledger()
        let r = CitationResolver.resolve("Hello! I'm doing well.", ledger: l, check: SupportCheck(sources: l.sources))
        XCTAssertTrue(r.citations.isEmpty)
        XCTAssertEqual(r.text, "Hello! I'm doing well.")
    }

    func testMarkerVariantsAreNormalized() {
        XCTAssertEqual(
            CitationResolver.normalizingMarkers(in: "a [1, 3]. b [2-4]. c 【1】 d [^2] e [Source 3]"),
            "a [1][3]. b [2][3][4]. c [1] d [2] e [3]")
        XCTAssertEqual(CitationResolver.normalizingMarkers(in: "x [1] [2]."), "x [1][2].")
        XCTAssertEqual(CitationResolver.normalizingMarkers(in: "In [1990] and [2019]."), "In [1990] and [2019].")
    }

    func testClaimIsTheSentenceBeforeTheMarker() {
        let line = "First fact here. Second one. Emus eat plants and insects. [2] Next one."
        let m = CitationResolver.markers(in: line)[0]
        XCTAssertEqual(CitationResolver.claim(for: m, in: line), "Emus eat plants and insects")
        let named = "It passed in 1965. It was signed by Lyndon B. Johnson on August 6 [1]."
        XCTAssertEqual(
            CitationResolver.claim(for: CitationResolver.markers(in: named)[0], in: named),
            "It was signed by Lyndon B. Johnson on August 6")
        let row = "| Emu | 50 km/h [2] |"
        XCTAssertEqual(CitationResolver.claim(for: CitationResolver.markers(in: row)[0], in: row), "Emu   50 km/h")
    }

    func testMarkersInCodeBlocksAreLeftAlone() {
        let l = ledger()
        let r = CitationResolver.resolve("```\nlet a = b[1]\n```", ledger: l, check: nil)
        XCTAssertEqual(r.text, "```\nlet a = b[1]\n```")
        XCTAssertTrue(r.citations.isEmpty)
    }

    func testHistoryDropsOldMarkers() {
        XCTAssertEqual(AgentPrompt.historyText("Signed in 1965 [2]. Yes [1][3]."), "Signed in 1965. Yes.")
    }

    // MARK: Sources and tools

    func testLedgerKeepsIDsStable() {
        var l = SourceLedger()
        XCTAssertEqual(l.add(archiveID: "a", path: "X", title: "X", passage: "one"), 1)
        XCTAssertEqual(l.add(archiveID: "a", path: "Y", title: "Y", passage: "two"), 2)
        XCTAssertEqual(l.add(archiveID: "a", path: "X", title: "X", passage: "three"), 1)
        XCTAssertEqual(l.source(id: 1)?.passages, ["one", "three"])
    }

    func testToolArgumentsAreLenient() {
        XCTAssertEqual(ToolArguments(json: #"{"queries": "emu diet"}"#).strings("queries"), ["emu diet"])
        XCTAssertEqual(ToolArguments(json: #"{"queries": "[\"a\", \"b\"]"}"#).strings("queries"), ["a", "b"])
        XCTAssertEqual(ToolArguments(json: #"{"id": "[2]"}"#).int("id"), 2)
        XCTAssertEqual(ToolArguments(json: #"{"id": 3.0}"#).int("id"), 3)
        XCTAssertEqual(LibrarySearchTool.queries(ToolArguments(json: #"{"query": "emu"}"#)), ["emu"])
    }

    func testSearchStatusShowsTheModelsQueries() {
        let tool = LibrarySearchTool(
            reader: LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: []), libraryName: "Wikipedia",
            archiveNames: [:])
        XCTAssertEqual(
            tool.status(for: ToolArguments(json: #"{"queries": ["emu diet", "emu speed"]}"#), ledger: SourceLedger()),
            "Searching Wikipedia for “emu diet” and “emu speed”")
    }

    func testRepeatedSearchIsNotRunAgain() {
        var ledger = SourceLedger()
        ledger.noteQuery("emu diet")
        let outcome = LibrarySearchTool.search(
            ["Emu Diet"], reader: LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: []), archiveNames: [:],
            ledger: ledger)
        XCTAssertTrue(outcome.text.hasPrefix("You already searched for that"), outcome.text)
        XCTAssertEqual(outcome.ledger.queries, ["emu diet"])
    }

    func testPassagePickerAddsMatchingParagraphs() {
        let text = """
            The emu is a large flightless bird endemic to Australia, and the second-largest living bird by height.
            Taxonomy and naming history of the species, described first by explorers in the eighteenth century.
            Emus can travel great distances, and when necessary can sprint at 50 km/h for a short while.
            Plumage varies with environmental factors, giving the bird natural camouflage in the bush.
            """
        let passage = PassagePicker.pick(text, queries: ["emu sprint speed"], budget: 260, leadBudget: 110)
        XCTAssertTrue(passage.hasPrefix("The emu is a large flightless bird"), passage)
        XCTAssertTrue(passage.contains("sprint at 50 km/h"), passage)
        XCTAssertFalse(passage.contains("Plumage"), passage)
    }

    func testSearchKeepsArticlesAboutTheQuery() {
        func relevant(_ title: String, _ opening: String, _ query: String) -> Bool {
            LibrarySearchTool.isRelevant(title, opening: opening, to: Set(TextMatch.terms(query)))
        }
        XCTAssertTrue(relevant("Emu", "The emu is the second-tallest living bird.", "emu diet"))
        XCTAssertTrue(relevant("Emu", "The emu is the second-tallest living bird.", "emu top running speed"))
        XCTAssertTrue(
            relevant(
                "Myocardial infarction", "A myocardial infarction, commonly known as a heart attack, occurs when…",
                "heart attack symptoms"))
        XCTAssertTrue(
            relevant("Elvis Presley", "Elvis Aaron Presley (January 8, 1935 – August 16, 1977)", "Elvis Presley death age"))
        XCTAssertTrue(
            relevant(
                "Thirteenth Amendment to the United States Constitution",
                "The Thirteenth Amendment abolished slavery.", "Thirteenth Amendment ratification date"))
        XCTAssertFalse(
            relevant("Space", "Space tourism has been a dream of humanity for millennia.", "solar eclipse frequency"))
        XCTAssertFalse(
            relevant(
                "The Paris Concilium", "The Paris Concilium was a 1348 document on the cause of the plague.",
                "solar eclipse cause"))
        XCTAssertFalse(
            relevant(
                "Providence/College Hill", "College Hill is a district in Providence, Rhode Island.",
                "Voting Rights Act president signed"))
    }

    func testPassagePickerSkipsReferencesBreadcrumbsAndRepeats() {
        let text = """
            Travel topics > Space > Astronomy > Solar eclipses
            A solar eclipse is an astronomical phenomenon in which the sun is obscured by the moon.
            145.825 MHz: packet communications in the very high frequency range
            145.825 MHz: packet communications in the very high frequency range
            ↑ Brewer, Bryan (January 14, 1998). "What Causes an Eclipse?". Earth View. Retrieved 2012.
            """
        let passage = PassagePicker.pick(text, queries: ["solar eclipse frequency"], budget: 900, leadBudget: 100)
        XCTAssertTrue(passage.hasPrefix("A solar eclipse"), passage)
        XCTAssertEqual(passage.components(separatedBy: "145.825 MHz").count, 2, passage)
        XCTAssertFalse(passage.contains("Brewer"), passage)
    }

    func testLeakedToolMarkupIsRemoved() {
        XCTAssertEqual(
            AnswerAgent.withoutToolMarkup("Sure.<tool_call>\n<function=search>\n<parameter=queries>x</parameter></function></tool_call>"),
            "Sure.")
        XCTAssertEqual(AnswerAgent.withoutToolMarkup("Hi <|tool_call>call:search{}<tool_call|>"), "Hi ")
    }

    // MARK: Agent loop

    func testModelDrivenSearchThenAnswer() async {
        let engine = ScriptedEngine([
            [.toolCalls([EngineToolCall(id: "c1", name: "search", argumentsJSON: #"{"queries":["emu speed"]}"#)])],
            [.text("Emus can sprint at 50 km/h [1].")],
        ])
        let agent = AnswerAgent(engine: engine, tools: [FakeSearch()])
        var statuses: [String?] = []
        let answer = await agent.run([EngineMessage(role: .user, content: "How fast is an emu?")]) { event in
            if case .status(let s) = event { statuses.append(s) }
        }
        XCTAssertEqual(answer, "Emus can sprint at 50 km/h [1].")
        XCTAssertEqual(agent.trace.steps.map(\.name), ["search"])
        XCTAssertEqual(statuses.first ?? nil, "Searching for emu speed")
        XCTAssertEqual(agent.ledger.sources.map(\.title), ["Emu"])
        // The second pass sees the assistant's call and the tool result.
        XCTAssertEqual(engine.received[1].suffix(2).map(\.role), [.assistant, .tool])
    }

    func testSmallTalkNeedsNoTools() async {
        let engine = ScriptedEngine([[.text("Hi! "), .text("I'm well.")]])
        let agent = AnswerAgent(engine: engine, tools: [FakeSearch()])
        let answer = await agent.run([EngineMessage(role: .user, content: "Hi")]) { _ in }
        XCTAssertEqual(answer, "Hi! I'm well.")
        XCTAssertTrue(agent.trace.steps.isEmpty)
        XCTAssertNotNil(agent.trace.firstTextAt)
    }

    func testEndlessToolCallsAreCutOff() async {
        let call = EngineStreamEvent.Kind.toolCalls([EngineToolCall(id: "c", name: "search", argumentsJSON: "{}")])
        let engine = ScriptedEngine(Array(repeating: [call], count: 10))
        let agent = AnswerAgent(engine: engine, tools: [FakeSearch()])
        _ = await agent.run([EngineMessage(role: .user, content: "?")]) { _ in }
        XCTAssertEqual(agent.trace.steps.count, AnswerAgent.maxToolRounds + 2)
        XCTAssertTrue(agent.trace.steps.last?.result.hasPrefix("That's enough research") ?? false)
    }

    func testRejectedCallGetsOneRetry() async {
        let engine = ScriptedEngine([
            [.rejectedToolCall("<tool_call>{bad</tool_call>")],
            [.text("Answer.")],
        ])
        let agent = AnswerAgent(engine: engine, tools: [FakeSearch()])
        let answer = await agent.run([EngineMessage(role: .user, content: "?")]) { _ in }
        XCTAssertEqual(answer, "Answer.")
        XCTAssertEqual(agent.trace.rejectedCalls.count, 1)
        XCTAssertEqual(engine.received[1].last?.role, .user)
    }

    func testMemoryCallsReportTheirEffectAndDontCountAsResearch() async {
        let remember = EngineStreamEvent.Kind.toolCalls([
            EngineToolCall(id: "m", name: "memory_add", argumentsJSON: #"{"text":"I'm vegetarian."}"#)
        ])
        let engine = ScriptedEngine([[remember], [.text("Noted.")]])
        var saved: [String] = []
        let memory = MemoryAgentTool(spec: MemoryTools.specs.first { $0.name == MemoryTools.add }!) { call in
            saved.append(call.argumentsJSON)
            return ("Saved.", .added)
        }
        let agent = AnswerAgent(engine: engine, tools: [FakeSearch(), memory])
        var effects: [ToolEffect] = []
        var statuses: [String?] = []
        let answer = await agent.run([EngineMessage(role: .user, content: "I'm vegetarian.")]) { event in
            if case .effect(let e) = event { effects.append(e) }
            if case .status(let s) = event { statuses.append(s) }
        }
        XCTAssertEqual(answer, "Noted.")
        XCTAssertEqual(effects, [.memory(.added)])
        XCTAssertEqual(statuses, ["Updating memory"])
        XCTAssertEqual(saved, [#"{"text":"I'm vegetarian."}"#])
        XCTAssertTrue(agent.ledger.sources.isEmpty)
    }

    func testCitingBeforeSearchingIsSentBackOnce() async {
        let engine = ScriptedEngine([
            [.text("Emus run at 50 km/h [1]"), .text(" and eat plants [2].")],
            [.toolCalls([EngineToolCall(id: "c1", name: "search", argumentsJSON: #"{"queries":["emu"]}"#)])],
            [.text("Emus can sprint at 50 km/h [1].")],
        ])
        let agent = AnswerAgent(engine: engine, tools: [FakeSearch()])
        var discarded = 0
        let answer = await agent.run([EngineMessage(role: .user, content: "Emus?")]) { event in
            if case .discardText = event { discarded += 1 }
        }
        XCTAssertEqual(answer, "Emus can sprint at 50 km/h [1].")
        XCTAssertEqual(discarded, 1)
        XCTAssertEqual(agent.trace.nudges.count, 1)
        XCTAssertEqual(agent.trace.steps.map(\.name), ["search"])
        XCTAssertEqual(engine.received[1].last?.role, .user)
    }
}

/// Replays one list of events per model pass and records what it was sent.
private final class ScriptedEngine: InferenceEngine, @unchecked Sendable {
    var isReady = true
    var modelName: String? = "scripted"
    private var script: [[EngineStreamEvent.Kind]]
    private(set) var received: [[EngineMessage]] = []

    init(_ script: [[EngineStreamEvent.Kind]]) { self.script = script }

    func load(modelDirectory: URL, modelID: String) async throws {}
    func unload() async {}

    func stream(messages: [EngineMessage], tools: [EngineToolSpec]) -> AsyncThrowingStream<EngineStreamEvent, Error> {
        received.append(messages)
        let events = script.isEmpty ? [.text("…")] : script.removeFirst()
        return AsyncThrowingStream { c in
            for e in events { c.yield(.init(kind: e)) }
            c.yield(.init(kind: .finished))
            c.finish()
        }
    }
}

private struct FakeSearch: AgentTool {
    var spec: EngineToolSpec { EngineToolSpec(name: "search", description: "", parametersJSONSchema: [:]) }

    func status(for arguments: ToolArguments, ledger: SourceLedger) -> String {
        "Searching for " + LibrarySearchTool.queries(arguments).joined(separator: ", ")
    }

    func run(_ arguments: ToolArguments, ledger: SourceLedger) async -> ToolOutcome {
        var ledger = ledger
        let id = ledger.add(archiveID: "w", path: "Emu", title: "Emu", passage: "Emus can sprint at 50 km/h.")
        return ToolOutcome(text: "[\(id)] Emu\nEmus can sprint at 50 km/h.", ledger: ledger)
    }
}
