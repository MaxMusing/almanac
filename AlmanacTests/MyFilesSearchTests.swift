import XCTest

@testable import Almanac

/// The user's own files in answers: found by the same search as the Library's archives,
/// merged with them, shown to the model and read by the same tools, and cited as "Your file".
final class MyFilesSearchTests: XCTestCase {
    private var store: MyFilesStore!
    private let lease = UUID().uuidString
    private let notes = UUID().uuidString

    override func setUpWithError() throws {
        store = try MyFilesStore.inMemory()
        try add(
            lease, title: "Apartment lease", kind: .pdf,
            chunks: [
                MyFileChunk(page: 1, ordinal: 0, text: "This lease is between the landlord and the tenant for the flat on Elm Street."),
                MyFileChunk(page: 2, ordinal: 1, text: "Rent of 1,450 dollars is due on the first day of each month."),
                MyFileChunk(page: 3, ordinal: 2, text: "Pets: one cat is allowed. Dogs need the landlord's written consent."),
                MyFileChunk(page: 3, ordinal: 3, text: "A pet deposit of 300 dollars is paid when the pet moves in."),
                MyFileChunk(page: 4, ordinal: 4, text: "Either side ends the lease with sixty days of written notice."),
            ])
        try add(
            notes, title: "Garden notes", kind: .markdown,
            chunks: [
                MyFileChunk(page: nil, ordinal: 0, text: "Sow peas in March, beans after the last frost."),
                MyFileChunk(page: nil, ordinal: 1, text: "The cat keeps digging up the seedlings by the fence."),
            ])
    }

    private func add(_ id: String, title: String, kind: MyFileKind, chunks: [MyFileChunk]) throws {
        try store.insert(
            MyFile(
                id: id, title: title, originalName: title, kind: kind, byteSize: 100, sha256: id, pageCount: nil, addedAt: Date(),
                status: .indexing))
        try store.finishIndexing(id: id, chunks: chunks, pageCount: kind == .pdf ? 4 : nil, scanned: false, note: nil)
    }

    private var index: MyFilesIndex { MyFilesIndex(store: store, files: (try? store.files()) ?? []) }

    private var reader: LibraryReader {
        LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: [], myFiles: index)
    }

    // MARK: Search

    func testQueriesMatchAnyOfTheirWords() {
        let query = MyFilesIndex.matchQuery("What does my lease say about pets?") ?? ""
        XCTAssertTrue(query.contains("\"lease\""), query)
        XCTAssertTrue(query.contains("\"pets\""), query)
        XCTAssertTrue(query.contains(" OR "), query)
        XCTAssertFalse(query.contains("?"))
        XCTAssertEqual(MyFilesIndex.matchQuery("heat-stroke"), "\"heat\" OR \"stroke\"")
        XCTAssertNil(MyFilesIndex.matchQuery("the of a"))
        XCTAssertNil(MyFilesIndex.matchQuery("   "))
    }

    func testHitsArePagesOfTheFileWithItsTitle() {
        let hits = index.search("lease pets", limit: 5)
        XCTAssertEqual(hits.first?.archiveID, MyFilesIndex.archiveID)
        XCTAssertEqual(hits.first?.path, "\(lease)#p3", "\(hits)")
        XCTAssertEqual(hits.first?.title, "Apartment lease, page 3")
        XCTAssertEqual(hits.first?.nameWords, 1, "the file's title names the lease")
        XCTAssertEqual(hits.map(\.path).filter { $0 == "\(lease)#p3" }.count, 1, "one hit per page")
        XCTAssertTrue(hits.allSatisfy { $0.score > 1 })
        XCTAssertFalse(hits.contains { $0.path.hasPrefix(notes) }, "the garden notes don't mention a lease or pets")
        XCTAssertEqual(index.search("lease pets", limit: 5), hits, "the same every time")
    }

    func testPassagesThatBarelyMatchAreLeftOut() {
        // "cat" alone is half of "cat fence": the garden note has both; the lease has only the cat.
        let hits = index.search("cat fence", limit: 5)
        XCTAssertEqual(hits.first?.path, "\(notes)#s1")
        XCTAssertEqual(hits.first?.title, "Garden notes")
        XCTAssertTrue(index.search("volcano eruption", limit: 5).isEmpty)
    }

    func testMergedAfterNamedArticlesAndBeforeMentions() {
        let named = LibrarySearchHit(archiveID: "wiki", title: "Lease", path: "A/Lease", snippet: nil, score: 1, nameWords: 1)
        let mention = LibrarySearchHit(archiveID: "wiki", title: "Tenant", path: "A/Tenant", snippet: nil, score: 0.9)
        let own = index.search("pet deposit", limit: 3)
        XCTAssertEqual(own.first?.nameWords, 0)
        let merged = LibraryQuery.merge([[named, mention], own], limit: 4)
        XCTAssertEqual(merged.first?.path, "A/Lease")
        XCTAssertEqual(merged[1].archiveID, MyFilesIndex.archiveID)
        XCTAssertEqual(merged[2].path, "A/Tenant")
        // A file whose title names the query, and whose page matches it well, comes first.
        let namedFile = index.search("lease pets", limit: 3)
        XCTAssertEqual(LibraryQuery.merge([[named, mention], namedFile], limit: 4).first?.archiveID, MyFilesIndex.archiveID)
        XCTAssertEqual(LibraryQuery.merge([[mention]], limit: 4), [mention], "nothing changes without My files")
    }

    func testReaderSearchesMyFilesBesideTheArchives() {
        XCTAssertEqual(reader.search("pet deposit", limit: 5).first?.path, "\(lease)#p3")
        XCTAssertEqual(reader.find("how much is the pet deposit", limit: 5).first?.path, "\(lease)#p3")
        XCTAssertEqual(reader.suggest("garden", limit: 5).map(\.title), ["Garden notes"])
        XCTAssertTrue(LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: []).search("pet deposit").isEmpty)
    }

    func testTitleSuggestionsListReadyFiles() throws {
        var files = try store.files()
        XCTAssertTrue(files.allSatisfy { $0.status == .ready })
        let found = MyFilesIndex(store: store, files: files).suggest("garden", limit: 5)
        XCTAssertEqual(found.map(\.title), ["Garden notes"])
        XCTAssertEqual(found.first?.path, "\(notes)#s0")
        files[0].status = .indexing
        files[1].status = .indexing
        XCTAssertTrue(MyFilesIndex(store: store, files: files).suggest("garden", limit: 5).isEmpty)
    }

    // MARK: Reading

    func testPassagesAndReadingAround() {
        XCTAssertEqual(
            index.passage(path: "\(lease)#p3"),
            "Pets: one cat is allowed. Dogs need the landlord's written consent.\nA pet deposit of 300 dollars is paid when the pet moves in.")
        let around = index.readText(path: "\(lease)#p3") ?? ""
        XCTAssertTrue(around.hasPrefix("Rent of 1,450"), around)
        XCTAssertTrue(around.hasSuffix("sixty days of written notice."), around)
        let garden = index.readText(path: "\(notes)#s0") ?? ""
        XCTAssertEqual(garden.components(separatedBy: "\n").count, 2, "the passage and the one after it")
        XCTAssertTrue(garden.hasPrefix("Sow peas in March"))
        XCTAssertNil(index.passage(path: "\(lease)#p9"))
        XCTAssertNil(index.readText(path: "nonsense"))
        XCTAssertEqual(reader.readPlain(archiveID: MyFilesIndex.archiveID, path: "\(lease)#p2", maxChars: 20), "This lease is betwee")
    }

    // MARK: Tools

    func testSearchToolShowsAndRecordsMyFiles() {
        let outcome = LibrarySearchTool.search(
            ["pet deposit lease"], reader: reader, archiveNames: [MyFilesIndex.archiveID: MyFilesIndex.name], ledger: SourceLedger())
        XCTAssertTrue(outcome.text.contains("[1] Apartment lease, page 3 (My files)"), outcome.text)
        XCTAssertTrue(outcome.text.contains("300 dollars"), outcome.text)
        let source = outcome.ledger.sources.first
        XCTAssertEqual(source?.archiveID, MyFilesIndex.archiveID)
        XCTAssertEqual(source?.path, "\(lease)#p3")
        XCTAssertEqual(source?.title, "Apartment lease, page 3")
    }

    func testReadToolReadsAroundTheCitedPage() async {
        var ledger = SourceLedger()
        ledger.add(archiveID: MyFilesIndex.archiveID, path: "\(lease)#p3", title: "Apartment lease, page 3", passage: "Pets: one cat.")
        let outcome = await LibraryReadTool(reader: reader).run(ToolArguments(json: #"{"id": 1}"#), ledger: ledger)
        XCTAssertTrue(outcome.text.hasPrefix("[1] Apartment lease, page 3"), outcome.text)
        XCTAssertTrue(outcome.text.contains("written consent"), outcome.text)
        XCTAssertEqual(outcome.ledger.sources.count, 1)
    }

    // MARK: Citations

    func testCitationSourceIsTheDayTheFileWasAdded() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let added = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12)))
        let source = CitationSource.myFile(addedAt: added, calendar: calendar)
        XCTAssertEqual(source.label, "Your file, added Dec 3, 2026")
        XCTAssertEqual(source.detail(now: added.addingTimeInterval(5 * 365 * 86_400)), "Your file, added Dec 3, 2026")
        XCTAssertNil(source.ageHint(now: added.addingTimeInterval(5 * 365 * 86_400)), "a user's file never reads as an old edition")
        XCTAssertEqual(source.spokenLabel(), "Source: Your file, added Dec 3, 2026")
        XCTAssertEqual(CitationSource.myFile(addedAt: nil).label, "Your file")
    }

    func testPromptLineIsShort() {
        XCTAssertFalse(AgentPrompt.myFiles.contains("\n"))
        XCTAssertLessThan(AgentPrompt.myFiles.count, 140)
        XCTAssertTrue(AgentPrompt.myFiles.contains("My files"))
    }
}
