import ImageIO
import XCTest

@testable import Almanac

/// Scanned pages of My files go to a model that reads images as pictures beside their OCR text:
/// which pages, how many, the cached picture within the vision token cap, and the conversation the
/// engine gets.
final class ScannedPageTests: XCTestCase {
    private let lease = UUID().uuidString
    private let system = EngineMessage(role: .system, content: "You are Almanac.")

    private func chunk(_ page: Int?, _ ordinal: Int, scanned: Bool) -> MyFileChunk {
        MyFileChunk(page: page, ordinal: ordinal, text: "Passage \(ordinal)", scanned: scanned)
    }

    private func picture(_ name: String) -> EngineImage {
        EngineImage(url: URL(fileURLWithPath: "/tmp/\(name).jpg"), width: 1_024, height: 1_280)
    }

    // MARK: Which pages

    func testOnlyScannedPagesForAModelThatReadsImages() {
        let target = MyFilePath(fileID: lease, anchor: .page(12))
        let chunks = [chunk(11, 10, scanned: false), chunk(12, 11, scanned: true), chunk(13, 12, scanned: true)]
        XCTAssertEqual(ScannedPages.pages(target: target, chunks: chunks, readsImages: true), [12, 13])
        // Without vision: the text only, exactly as before.
        XCTAssertEqual(ScannedPages.pages(target: target, chunks: chunks, readsImages: false), [])
        // A page with a text layer of its own is never drawn.
        XCTAssertEqual(ScannedPages.pages(target: target, chunks: chunks.map { chunk($0.page, $0.ordinal, scanned: false) }, readsImages: true), [])
    }

    func testThePageAskedForComesFirstAndAtMostTwo() {
        let target = MyFilePath(fileID: lease, anchor: .page(5))
        let chunks = [chunk(4, 3, scanned: true), chunk(5, 4, scanned: true), chunk(5, 5, scanned: true), chunk(6, 6, scanned: true)]
        XCTAssertEqual(ScannedPages.pages(target: target, chunks: chunks, readsImages: true), [5, 4])
        XCTAssertEqual(ScannedPages.maxPerRead, 2)
        // When the page asked for has text, its scanned neighbour still shows.
        let mixed = [chunk(5, 4, scanned: false), chunk(6, 5, scanned: true)]
        XCTAssertEqual(ScannedPages.pages(target: target, chunks: mixed, readsImages: true), [6])
    }

    func testPassagesOfFilesWithoutPagesGetNoPictures() {
        let target = MyFilePath(fileID: lease, anchor: .section(2))
        XCTAssertEqual(ScannedPages.pages(target: target, chunks: [chunk(nil, 2, scanned: true)], readsImages: true), [])
    }

    func testTheNoteNamesThePages() {
        XCTAssertEqual(
            ScannedPages.note(pages: [12]),
            "(Scanned page 12 is attached as a picture above. Read it yourself: the text below was read from the scan and may have mistakes.)")
        XCTAssertTrue(ScannedPages.note(pages: [12, 13]).hasPrefix("(Scanned pages 12 and 13 are attached as pictures above."))
    }

    func testPicturesTheToolCouldntDrawAreLeftOut() {
        let target = MyFilePath(fileID: lease, anchor: .page(2))
        let chunks = [chunk(1, 0, scanned: true), chunk(2, 1, scanned: true)]
        let drawn = LibraryReadTool.pictures(target: target, chunks: chunks, spec: ImageInputSpec()) { _, page, _ in
            page == 2 ? self.picture("p2") : nil
        }
        XCTAssertEqual(drawn.pages, [2])
        XCTAssertEqual(drawn.images, [picture("p2")])
    }

    // MARK: The read tool

    private func reader(scanned: Bool) throws -> LibraryReader {
        let store = try MyFilesStore.inMemory()
        try store.insert(
            MyFile(
                id: lease, title: "Apartment lease", originalName: "Lease.pdf", kind: .pdf, byteSize: 100, sha256: lease, pageCount: 3,
                addedAt: Date(), status: .indexing))
        try store.finishIndexing(
            id: lease,
            chunks: [
                MyFileChunk(page: 1, ordinal: 0, text: "This lease is between the landlord and the tenant for the flat on Elm Street."),
                MyFileChunk(page: 2, ordinal: 1, text: "Pets: one cat is allowed. Dogs need the landlord's written consent.", scanned: scanned),
                MyFileChunk(page: 3, ordinal: 2, text: "Either side ends the lease with sixty days of written notice.", scanned: scanned),
            ], pageCount: 3, scanned: scanned, note: nil)
        return LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: [], myFiles: MyFilesIndex(store: store, files: try store.files()))
    }

    private func ledger() -> SourceLedger {
        var ledger = SourceLedger()
        ledger.add(archiveID: MyFilesIndex.archiveID, path: "\(lease)#p2", title: "Apartment lease, page 2", passage: "Pets: one cat.")
        return ledger
    }

    func testReadingAScannedPageShowsItsPicture() async throws {
        let drawn = Pages()
        let tool = LibraryReadTool(reader: try reader(scanned: true), pageImages: ImageInputSpec()) { fileID, page, _ in
            drawn.add(page)
            return EngineImage(url: URL(fileURLWithPath: "/tmp/\(fileID)-p\(page).jpg"), width: 800, height: 1_024)
        }
        let outcome = await tool.run(ToolArguments(json: #"{"id": 1}"#), ledger: ledger())
        XCTAssertEqual(drawn.pages, [2, 3])
        XCTAssertEqual(outcome.images.map(\.url.lastPathComponent), ["\(lease)-p2.jpg", "\(lease)-p3.jpg"])
        XCTAssertTrue(outcome.text.hasPrefix(ScannedPages.note(pages: [2, 3]) + "\n[1] Apartment lease, page 2"), outcome.text)
        XCTAssertTrue(outcome.text.contains("written consent"), "the OCR text still comes along")
    }

    func testWithoutVisionTheReadIsTextOnly() async throws {
        let drawn = Pages()
        let tool = LibraryReadTool(reader: try reader(scanned: true), pageImages: nil) { _, page, _ in
            drawn.add(page)
            return nil
        }
        let outcome = await tool.run(ToolArguments(json: #"{"id": 1}"#), ledger: ledger())
        XCTAssertEqual(drawn.pages, [])
        XCTAssertEqual(outcome.images, [])
        XCTAssertTrue(outcome.text.hasPrefix("[1] Apartment lease, page 2"), outcome.text)
    }

    func testPagesWithTextAreNotDrawn() async throws {
        let tool = LibraryReadTool(reader: try reader(scanned: false), pageImages: ImageInputSpec()) { _, _, _ in
            XCTFail("a page with text needs no picture")
            return nil
        }
        let outcome = await tool.run(ToolArguments(json: #"{"id": 1}"#), ledger: ledger())
        XCTAssertEqual(outcome.images, [])
        XCTAssertTrue(outcome.text.hasPrefix("[1] Apartment lease, page 2"), outcome.text)
    }

    // MARK: What the engine gets

    @MainActor
    func testTheToolResultCarriesThePicturesToTheEngine() async throws {
        let engine = ScriptedVisionEngine([
            [.toolCalls([EngineToolCall(id: "r1", name: "read", argumentsJSON: #"{"id": 1}"#)])],
            [.text("One cat is allowed [1].")],
        ])
        let page = picture("page2")
        let agent = AnswerAgent(engine: engine, tools: [FakeRead(images: [page])])
        let answer = await agent.run([system, EngineMessage(role: .user, content: "Can I keep a cat?")]) { _ in }
        XCTAssertEqual(answer, "One cat is allowed [1].")
        let second = try XCTUnwrap(engine.received.last)
        XCTAssertEqual(second.map(\.role), [.system, .user, .assistant, .tool])
        XCTAssertEqual(second[3].images, [page])
        XCTAssertEqual(second[3].toolCallID, "r1")
        XCTAssertEqual(second.filter { $0.role != .tool }.flatMap(\.images), [], "the pictures are the tool's, not the user's")
        // The pass that reads them needs the vision load.
        XCTAssertEqual(EngineContainerKind.needed(for: second), .vision)
        XCTAssertEqual(EngineLoadPlan(textLoads: true, visionLoads: true).container(for: second), .vision)
        XCTAssertEqual(EngineLoadPlan(textLoads: true, visionLoads: false).container(for: second), .text)
    }

    @MainActor
    func testWhenTheVisionLoadFailsTheReadIsRetriedAsText() async throws {
        let engine = ScriptedVisionEngine([
            [.toolCalls([EngineToolCall(id: "r1", name: "read", argumentsJSON: #"{"id": 1}"#)])],
            [.error(ImageHistory.cantReadMessage)],
            [.text("One cat is allowed [1].")],
        ])
        let agent = AnswerAgent(engine: engine, tools: [FakeRead(images: [picture("page2")])])
        let answer = await agent.run([system, EngineMessage(role: .user, content: "Can I keep a cat?")]) { _ in }
        XCTAssertNil(agent.failure)
        XCTAssertEqual(answer, "One cat is allowed [1].")
        let last = try XCTUnwrap(engine.received.last?.last)
        XCTAssertEqual(last.role, .tool)
        XCTAssertEqual(last.images, [])
        XCTAssertEqual(last.content, "[1] Apartment lease, page 2\nPets: one cat is allowed.", "the note about pictures goes with them")
    }

    func testMockEngineRecordsPicturesOnToolResults() async throws {
        let engine = MockEngine()
        let page = picture("page7")
        let messages = [
            system, EngineMessage(role: .user, content: "Rent?"),
            EngineMessage(role: .assistant, content: "", toolCalls: [EngineToolCall(id: "r", name: "read", argumentsJSON: "{}")]),
            EngineMessage(role: .tool, content: "[1] Lease, page 7\nRent is due monthly.", toolCallID: "r", name: "read", images: [page]),
        ]
        for try await _ in engine.stream(messages: messages, tools: []) {}
        XCTAssertEqual(engine.receivedImages, [[page]])
        XCTAssertEqual(engine.receivedMessages.last?.last?.images, [page])
    }

    // MARK: Across the conversation

    func testOlderPicturesShareThePhotoBudget() {
        let spec = ImageInputSpec()
        let photos = EngineMessage(role: .user, content: "These?", images: (0..<4).map { picture("photo\($0)") })
        let read = EngineMessage(role: .tool, content: "[1] Lease", toolCallID: "r", name: "read", images: [picture("a"), picture("b")])
        let fitted = ImageHistory.fitting([system, photos, read], spec: spec)
        XCTAssertEqual(fitted[2].images.count, 2)
        XCTAssertEqual(fitted[1].images.count, 2)
        XCTAssertEqual(fitted[1].content, "[2 images shown earlier]\nThese?")
    }

    func testAModelThatCantReadImagesGetsTheTextWithoutANote() {
        let read = EngineMessage(role: .tool, content: "[1] Lease", toolCallID: "r", name: "read", images: [picture("a")])
        let stripped = ImageHistory.withoutImages([system, read], note: ImageHistory.unreadableNote)
        XCTAssertEqual(stripped[1].images, [])
        XCTAssertEqual(stripped[1].content, "[1] Lease", "the user attached nothing")
        let withNote = EngineMessage(role: .tool, content: ScannedPages.note(pages: [3]) + "\n[1] Lease", images: [picture("a")])
        XCTAssertEqual(ScannedPages.withoutPictures(withNote).content, "[1] Lease")
        XCTAssertEqual(ScannedPages.withoutPictures(withNote).images, [])
    }

    // MARK: The cached picture

    func testPagePicturesFitTheVisionTokenCapAndAreCached() throws {
        let dir = try MyFilesFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("lease.pdf")
        MyFilesFixtures.writePDF(pages: ["Page one has text of its own, plenty of it for the test.", nil], to: pdf)
        let cache = dir.appendingPathComponent("pages", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

        for spec in [ImageInputSpec(), ImageInputSpec(maxTokens: 1_024)] {
            let image = try MyFilePages.modelImage(pdf: pdf, fileID: lease, page: 2, spec: spec, cache: cache)
            XCTAssertEqual(image.url.lastPathComponent, MyFilePages.modelName(fileID: lease, page: 2, spec: spec))
            XCTAssertEqual(image.url.deletingLastPathComponent().path, cache.path)
            XCTAssertLessThanOrEqual(spec.tokens(width: image.width, height: image.height), spec.maxTokens)
            XCTAssertGreaterThan(spec.tokens(width: image.width, height: image.height), spec.maxTokens * 3 / 4, "uses most of the cap")
            XCTAssertEqual(Double(image.width) / Double(image.height), 612.0 / 792.0, accuracy: 0.02)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(image.url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
            let mode = try FileManager.default.attributesOfItem(atPath: image.url.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)
            XCTAssertEqual(try MyFilePages.modelImage(pdf: pdf, fileID: lease, page: 2, spec: spec, cache: cache), image)
        }
        XCTAssertThrowsError(try MyFilePages.modelImage(pdf: pdf, fileID: "../etc", page: 1, spec: ImageInputSpec(), cache: cache))
    }

    func testACachedPictureThatIsALinkIsNotFollowed() throws {
        let dir = try MyFilesFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("lease.pdf")
        MyFilesFixtures.writePDF(pages: [nil], to: pdf)
        let cache = dir.appendingPathComponent("pages", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let outside = dir.appendingPathComponent("secret.jpg")
        try Data("not yours".utf8).write(to: outside)
        let spec = ImageInputSpec()
        let planted = cache.appendingPathComponent(MyFilePages.modelName(fileID: lease, page: 1, spec: spec))
        try FileManager.default.createSymbolicLink(at: planted, withDestinationURL: outside)

        // The page drawn at full size first gets a planted link too.
        let drawnName = MyFilePages.name(fileID: lease, page: 1, maxLongSide: MyFilePDF.ocrLongSide)
        try FileManager.default.createSymbolicLink(at: cache.appendingPathComponent(drawnName), withDestinationURL: outside)

        let image = try MyFilePages.modelImage(pdf: pdf, fileID: lease, page: 1, spec: spec, cache: cache)
        XCTAssertTrue(MyFilePages.isPlainFile(image.url), "the link was replaced by a drawn page")
        XCTAssertTrue(MyFilePages.isPlainFile(cache.appendingPathComponent(drawnName)))
        XCTAssertEqual(try Data(contentsOf: outside), Data("not yours".utf8))
    }
}

/// Pages a stand-in drew, from any thread.
private final class Pages: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Int] = []
    var pages: [Int] { lock.withLock { list } }
    func add(_ page: Int) { lock.withLock { list.append(page) } }
}

/// A model that reads images: replays one list of events per pass and records what it was sent.
private final class ScriptedVisionEngine: InferenceEngine, @unchecked Sendable {
    var isReady = true
    var modelName: String? = "scripted"
    var imageInput: ImageInputSpec? { ImageInputSpec() }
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

/// `read` of a scanned lease page, with its pictures.
private struct FakeRead: AgentTool {
    var images: [EngineImage]
    var spec: EngineToolSpec { EngineToolSpec(name: "read", description: "", parametersJSONSchema: [:]) }

    func status(for arguments: ToolArguments, ledger: SourceLedger) -> String { "Reading" }

    func run(_ arguments: ToolArguments, ledger: SourceLedger) async -> ToolOutcome {
        var ledger = ledger
        let id = ledger.add(archiveID: MyFilesIndex.archiveID, path: "x#p2", title: "Apartment lease, page 2", passage: "Pets: one cat is allowed.")
        return ToolOutcome(
            text: ScannedPages.note(pages: [2]) + "\n[\(id)] Apartment lease, page 2\nPets: one cat is allowed.", ledger: ledger, images: images)
    }
}
