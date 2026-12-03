import AppKit
import XCTest

@testable import Almanac

/// Where attached photos live, how they're recorded on a message, and what a drop or paste brings in.
final class ImageAttachmentTests: XCTestCase {
    private var base: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: base)
    }

    private let prepared = ImagePreparer.Prepared(data: Data([0xFF, 0xD8, 0xFF, 0xD9]), width: 640, height: 480)

    private func permissions(_ url: URL) -> Int? {
        ((try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber).map { $0.intValue & 0o777 }
    }

    // MARK: Store

    func testSavedPhotosLiveInAnOwnerOnlyFolderPerThread() throws {
        let thread = UUID().uuidString
        let image = try AttachmentStore.save(prepared, threadID: thread, base: base)
        XCTAssertEqual(image.path, "\(thread)/\(image.id).jpg")
        XCTAssertEqual(image.threadID, thread)
        XCTAssertEqual([image.width, image.height], [640, 480])
        let url = try XCTUnwrap(AttachmentStore.url(for: image, base: base))
        XCTAssertEqual(try Data(contentsOf: url), prepared.data)
        XCTAssertEqual(permissions(url.deletingLastPathComponent()), 0o700)
    }

    func testPathsOutsideTheFolderAreNeverRead() throws {
        let thread = UUID().uuidString
        let saved = try AttachmentStore.save(prepared, threadID: thread, base: base)
        let outside = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try prepared.data.write(to: outside)
        defer { try? fm.removeItem(at: outside) }
        for path in [
            "../\(outside.lastPathComponent)", "\(thread)/../../\(outside.lastPathComponent)", outside.path,
            "\(thread)/x/\(saved.id).jpg", "\(thread)/\(saved.id).png", ".hidden/\(saved.id).jpg", "\(thread)/", "",
        ] {
            XCTAssertNil(AttachmentStore.url(for: MessageImage(id: "x", path: path, width: 1, height: 1), base: base), path)
        }
        // A symlink inside the folder that leads out of it.
        let link = base.appendingPathComponent(thread).appendingPathComponent("\(UUID().uuidString).jpg")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertNil(AttachmentStore.url(for: MessageImage(id: "l", path: "\(thread)/\(link.lastPathComponent)", width: 1, height: 1), base: base))
        // A thread folder that is a symlink to somewhere else.
        let elsewhere = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: elsewhere) }
        try prepared.data.write(to: elsewhere.appendingPathComponent("a.jpg"))
        let linkedThread = UUID().uuidString
        try fm.createSymbolicLink(at: base.appendingPathComponent(linkedThread), withDestinationURL: elsewhere)
        XCTAssertNil(AttachmentStore.url(for: MessageImage(id: "a", path: "\(linkedThread)/a.jpg", width: 1, height: 1), base: base))
        XCTAssertNil(AttachmentStore.folder(threadID: linkedThread, base: base, create: true))
        XCTAssertThrowsError(try AttachmentStore.save(prepared, threadID: linkedThread, base: base))
        // Missing files aren't returned either.
        XCTAssertNil(AttachmentStore.url(for: MessageImage(id: "m", path: "\(thread)/\(UUID().uuidString).jpg", width: 1, height: 1), base: base))
    }

    func testThreadIdsMustBePlainNames() {
        XCTAssertTrue(AttachmentStore.isSafeName(UUID().uuidString))
        XCTAssertTrue(AttachmentStore.isSafeName(UUID().uuidString + ".jpg"))
        for bad in ["", ".", "..", "a/b", "../a", ".hidden", "a..b", "café", String(repeating: "a", count: 65)] {
            XCTAssertFalse(AttachmentStore.isSafeName(bad), bad)
        }
        XCTAssertThrowsError(try AttachmentStore.save(prepared, threadID: "../escape", base: base))
    }

    func testPhotosMoveToTheThreadTheyAreSentIn() throws {
        let first = UUID().uuidString
        let second = UUID().uuidString
        let image = try AttachmentStore.save(prepared, threadID: first, base: base)
        let moved = try XCTUnwrap(AttachmentStore.move(image, toThread: second, base: base))
        XCTAssertEqual(moved.threadID, second)
        XCTAssertEqual(moved.id, image.id)
        XCTAssertNil(AttachmentStore.url(for: image, base: base))
        XCTAssertNotNil(AttachmentStore.url(for: moved, base: base))
        XCTAssertEqual(AttachmentStore.move(moved, toThread: second, base: base), moved)
        AttachmentStore.remove(moved, base: base)
        XCTAssertNil(AttachmentStore.move(moved, toThread: first, base: base))
    }

    func testDeletingAThreadDeletesItsPhotos() throws {
        let thread = UUID().uuidString
        let other = UUID().uuidString
        _ = try AttachmentStore.save(prepared, threadID: thread, base: base)
        let kept = try AttachmentStore.save(prepared, threadID: other, base: base)
        AttachmentStore.removeThread(thread, base: base)
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent(thread).path))
        XCTAssertNotNil(AttachmentStore.url(for: kept, base: base))
        // Names that aren't one plain folder do nothing.
        AttachmentStore.removeThread("..", base: base)
        AttachmentStore.removeThread("", base: base)
        XCTAssertTrue(fm.fileExists(atPath: base.path))
    }

    // MARK: Database

    func testMessagesKeepTheirPhotos() throws {
        let db = try Database(path: base.appendingPathComponent("threads.sqlite").path)
        let thread = try db.createThread()
        let image = MessageImage(id: "p", path: "\(thread.id)/p.jpg", width: 800, height: 600)
        var question = ChatMessage(
            id: UUID().uuidString, threadID: thread.id, role: .user, content: "", createdAt: Date(), thinking: nil,
            thinkingDuration: nil, citations: [], isStreaming: false)
        question.images = [image]
        try db.upsertMessage(question)
        let plain = ChatMessage(
            id: UUID().uuidString, threadID: thread.id, role: .assistant, content: "A heron.", createdAt: Date().addingTimeInterval(1),
            thinking: nil, thinkingDuration: nil, citations: [], isStreaming: false)
        try db.upsertMessage(plain)
        XCTAssertEqual(try db.messages(threadID: thread.id).map(\.images), [[image], []])

        // Editing the text keeps the photos.
        question.content = "What bird is this?"
        try db.upsertMessage(question)
        XCTAssertEqual(try db.messages(threadID: thread.id).first?.images, [image])
    }

    // MARK: Drops and pastes

    func testDropsSplitIntoImagesAndDocuments() {
        let urls = ["a.png", "b.JPG", "c.heic", "d.pdf", "e.txt", "f.docx", "g.webp", "h"].map { URL(fileURLWithPath: "/tmp/\($0)") }
        let web = URL(string: "https://example.com/cat.png")!
        let folder = URL(fileURLWithPath: "/tmp/folder", isDirectory: true)
        let (images, documents) = ComposerDrop.classify(urls + [web, folder])
        XCTAssertEqual(images.map(\.lastPathComponent), ["a.png", "b.JPG", "c.heic", "g.webp"])
        XCTAssertEqual(documents.map(\.lastPathComponent), ["d.pdf", "e.txt", "f.docx", "h"])
    }

    private func withPasteboard(_ body: (NSPasteboard) -> Void) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        body(pasteboard)
    }

    func testPastedImageBytesAreAttached() {
        withPasteboard { pasteboard in
            pasteboard.setData(Data([1, 2, 3]), forType: .png)
            XCTAssertEqual(ComposerDrop.pasted(from: pasteboard), .image(Data([1, 2, 3])))
        }
    }

    func testPastedTextStaysText() {
        withPasteboard { pasteboard in
            pasteboard.setString("hello", forType: .string)
            pasteboard.setData(Data([1, 2, 3]), forType: .tiff)
            XCTAssertNil(ComposerDrop.pasted(from: pasteboard))
        }
        withPasteboard { pasteboard in
            XCTAssertNil(ComposerDrop.pasted(from: pasteboard))
        }
    }

    func testCopiedFilesComeBeforeTheirNames() {
        withPasteboard { pasteboard in
            let photo = URL(fileURLWithPath: "/tmp/photo.png")
            let doc = URL(fileURLWithPath: "/tmp/notes.pdf")
            pasteboard.writeObjects([photo as NSURL, doc as NSURL])
            XCTAssertEqual(ComposerDrop.pasted(from: pasteboard), .files(images: [photo], documents: [doc]))
        }
    }

    // MARK: Prompt and layout

    func testAPhotoWithoutWordsAsksWhatItShows() {
        XCTAssertEqual(ImageHistory.question("", imageCount: 1), "What's in this image?")
        XCTAssertEqual(ImageHistory.question("  \n", imageCount: 2), "What's in these images?")
        XCTAssertEqual(ImageHistory.question("Which bird?", imageCount: 1), "Which bird?")
        XCTAssertEqual(ImageHistory.question("", imageCount: 0), "")
    }

    func testBubblePhotosKeepTheirShape() {
        XCTAssertEqual(MessageImageStrip.displaySize(width: 1_280, height: 960, count: 1), CGSize(width: 240, height: 180))
        XCTAssertEqual(MessageImageStrip.displaySize(width: 100, height: 80, count: 1), CGSize(width: 100, height: 80))
        XCTAssertEqual(MessageImageStrip.displaySize(width: 4_000, height: 100, count: 1), CGSize(width: 240, height: 48))
        XCTAssertEqual(MessageImageStrip.displaySize(width: 1_280, height: 960, count: 3), CGSize(width: 112, height: 112))
    }
}
