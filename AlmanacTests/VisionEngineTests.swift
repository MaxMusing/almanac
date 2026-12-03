import XCTest

@testable import Almanac

/// Which load answers a conversation, how photos are budgeted across a thread, and the image plumbing.
final class VisionEngineTests: XCTestCase {
    private func image(_ name: String = UUID().uuidString, width: Int = 1_024, height: Int = 1_280) -> EngineImage {
        EngineImage(url: URL(fileURLWithPath: "/tmp/\(name).jpg"), width: width, height: height)
    }

    private let system = EngineMessage(role: .system, content: "You are Almanac.")

    // MARK: Which load

    func testMessagesDefaultToNoImages() {
        XCTAssertEqual(EngineMessage(role: .user, content: "Hi").images, [])
    }

    func testTextOnlyConversationsNeedTheTextLoad() {
        let messages = [system, EngineMessage(role: .user, content: "Hi"), EngineMessage(role: .assistant, content: "Hello")]
        XCTAssertEqual(EngineContainerKind.needed(for: messages), .text)
        XCTAssertEqual(EngineLoadPlan(visionLoads: true).container(for: messages), .text)
    }

    func testAPhotoAnywhereInTheConversationNeedsTheVisionLoad() {
        let messages = [
            system, EngineMessage(role: .user, content: "What's this?", images: [image()]),
            EngineMessage(role: .assistant, content: "A heron."), EngineMessage(role: .user, content: "Where do they live?"),
        ]
        XCTAssertEqual(EngineContainerKind.needed(for: messages), .vision)
        XCTAssertEqual(EngineLoadPlan(visionLoads: true).container(for: messages), .vision)
    }

    /// Text thread, photo, follow-up in the photo thread, then back to a text thread.
    func testSwapsToVisionForAPhotoThreadAndBackForTextThreads() {
        let plan = EngineLoadPlan(visionLoads: true)
        let text = [system, EngineMessage(role: .user, content: "Hi")]
        let photo = [system, EngineMessage(role: .user, content: "", images: [image()])]
        let followUp = photo + [EngineMessage(role: .assistant, content: "A heron."), EngineMessage(role: .user, content: "Big?")]
        XCTAssertEqual([text, photo, followUp, text].map(plan.container(for:)), [.text, .vision, .vision, .text])
    }

    func testAModelThatCantReadPhotosStaysOnTheTextLoad() {
        let plan = EngineLoadPlan(visionLoads: false)
        let photo = [system, EngineMessage(role: .user, content: "What's this?", images: [image()])]
        XCTAssertEqual(plan.container(for: photo), .text)
        XCTAssertFalse(plan.readsImages(with: .text))
        XCTAssertFalse(plan.readsImages(with: .vision))
    }

    /// A model only the vision loader reads answers everything with it, as before.
    func testOnlyVisionLoaderMeansVisionForEverything() {
        let plan = EngineLoadPlan(textLoads: false, visionLoads: false)
        XCTAssertEqual(plan.container(for: [system, EngineMessage(role: .user, content: "Hi")]), .vision)
        XCTAssertFalse(plan.readsImages(with: .vision))
        XCTAssertTrue(EngineLoadPlan(textLoads: false, visionLoads: true).readsImages(with: .vision))
    }

    // MARK: Image size

    func testTokenCapIsSmallerOn16GBMacs() {
        XCTAssertEqual(ImageInputSpec.maxTokens(physicalMemory: 16 << 30), 1_024)
        XCTAssertEqual(ImageInputSpec.maxTokens(physicalMemory: 18 << 30), 1_280)
        XCTAssertEqual(ImageInputSpec.maxTokens(physicalMemory: 128 << 30), 1_280)
    }

    func testTokenSizeComesFromTheModelsConfig() {
        let preprocessor = Data(#"{"patch_size": 16, "merge_size": 2, "temporal_patch_size": 2}"#.utf8)
        let config = Data(#"{"vision_config": {"patch_size": 14, "spatial_merge_size": 2}}"#.utf8)
        XCTAssertEqual(ImageInputSpec.factor(preprocessorConfig: preprocessor, config: config), 32)
        XCTAssertEqual(ImageInputSpec.factor(preprocessorConfig: nil, config: config), 28)
        XCTAssertEqual(ImageInputSpec.factor(preprocessorConfig: nil, config: nil), 32)
        XCTAssertEqual(ImageInputSpec.factor(preprocessorConfig: Data("not json".utf8), config: nil), 32)
        let absurd = Data(#"{"patch_size": 1000, "merge_size": 2}"#.utf8)
        XCTAssertEqual(ImageInputSpec.factor(preprocessorConfig: absurd, config: nil), 32)
    }

    func testSpecReadsTheModelFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"patch_size": 14, "merge_size": 2}"#.utf8).write(to: dir.appendingPathComponent("preprocessor_config.json"))
        let spec = ImageInputSpec(modelDirectory: dir, physicalMemory: 32 << 30)
        XCTAssertEqual(spec, ImageInputSpec(factor: 28, maxTokens: 1_280))
        XCTAssertEqual(spec.maxPixels, 28 * 28 * 1_280)
    }

    func testTokensCountStartedTiles() {
        let spec = ImageInputSpec()
        XCTAssertEqual(spec.tokens(width: 1_024, height: 1_280), 1_280)
        XCTAssertEqual(spec.tokens(width: 1_025, height: 1_280), 33 * 40)
        XCTAssertEqual(spec.tokens(width: 10, height: 10), 1)
    }

    // MARK: Photos across a thread

    func testOlderPhotosBecomeANoteWhenTheThreadHasTooMany() {
        let spec = ImageInputSpec()
        let turns = (0..<5).map { EngineMessage(role: .user, content: "Photo \($0)", images: [image("p\($0)")]) }
        let fitted = ImageHistory.fitting([system] + turns, spec: spec)
        XCTAssertEqual(fitted.flatMap(\.images).map(\.url.lastPathComponent), ["p1.jpg", "p2.jpg", "p3.jpg", "p4.jpg"])
        XCTAssertEqual(fitted[1].content, "[image shown earlier]\nPhoto 0")
        XCTAssertEqual(fitted[5].content, "Photo 4")
    }

    func testTheNewestMessagesFourPhotosAlwaysFit() {
        let spec = ImageInputSpec(maxTokens: 1_024)
        let full = (0..<4).map { image("n\($0)", width: 1_024, height: 1_024) }
        let older = EngineMessage(role: .user, content: "", images: [image("old", width: 64, height: 64)])
        let fitted = ImageHistory.fitting([system, older, EngineMessage(role: .user, content: "Compare", images: full)], spec: spec)
        XCTAssertEqual(fitted[2].images, full)
        // Even a small older photo goes once the budget is spent: the latest run is kept.
        XCTAssertEqual(fitted[1].images, [])
        XCTAssertEqual(fitted[1].content, "[image shown earlier]")
    }

    func testSmallPhotosAllFit() {
        let turns = (0..<10).map { EngineMessage(role: .user, content: "", images: [image("s\($0)", width: 200, height: 150)]) }
        XCTAssertEqual(ImageHistory.fitting(turns, spec: ImageInputSpec()), turns)
    }

    func testSeveralDroppedPhotosShareOneNote() {
        let spec = ImageInputSpec()
        let old = EngineMessage(role: .user, content: "Two", images: [image(), image()])
        let new = EngineMessage(role: .user, content: "Four", images: (0..<4).map { _ in image() })
        XCTAssertEqual(ImageHistory.fitting([old, new], spec: spec)[0].content, "[2 images shown earlier]\nTwo")
    }

    func testPhotosAModelCantReadBecomeANote() {
        let messages = [system, EngineMessage(role: .user, content: "What's this?", images: [image()])]
        let stripped = ImageHistory.withoutImages(messages, note: ImageHistory.unreadableNote)
        XCTAssertEqual(stripped[1].images, [])
        XCTAssertEqual(stripped[1].content, "[The user attached an image, but this model can't read images.]\nWhat's this?")
        XCTAssertEqual(stripped[0], system)
        // Chores like titles drop them silently.
        XCTAssertEqual(ImageHistory.withoutImages(messages, note: nil)[1], EngineMessage(role: .user, content: "What's this?"))
    }

    // MARK: Plumbing

    func testMockEngineRecordsThePhotosItIsSent() async throws {
        let engine = MockEngine()
        XCTAssertNil(engine.imageInput)
        let photo = image("heron")
        let stream = engine.stream(messages: [system, EngineMessage(role: .user, content: "What's this?", images: [photo])], tools: [])
        for try await _ in stream {}
        XCTAssertEqual(engine.receivedImages, [[photo]])
    }
}
