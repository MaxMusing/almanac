import XCTest

@testable import Almanac

/// Documents dropped or pasted in the chat: which go to My files, what the composer says about
/// them, and the line the next question carries for the model.
final class ComposerFilesTests: XCTestCase {
    private func file(_ title: String, name: String, status: MyFile.Status = .ready, note: String? = nil) -> MyFile {
        MyFile(
            id: UUID().uuidString, title: title, originalName: name, kind: .pdf, byteSize: 2_048, sha256: UUID().uuidString,
            pageCount: 3, addedAt: Date(), status: status, note: note)
    }

    // MARK: Classification

    func testDocumentsMyFilesReadsAreSplitFromTheRest() {
        let urls = ["Lease.PDF", "notes.md", "report.docx", "page.htm", "book.epub", "song.mp3", "archive.zip", "README"]
            .map { URL(fileURLWithPath: "/tmp/\($0)") }
        let (readable, unreadable) = ComposerFiles.split(urls)
        XCTAssertEqual(readable.map(\.lastPathComponent), ["Lease.PDF", "notes.md", "report.docx", "page.htm", "book.epub"])
        XCTAssertEqual(unreadable.map(\.lastPathComponent), ["song.mp3", "archive.zip", "README"])
    }

    func testADroppedRTFDIsADocumentButAFolderIsNothing() {
        let rtfd = URL(fileURLWithPath: "/tmp/Letter.rtfd", isDirectory: true)
        let folder = URL(fileURLWithPath: "/tmp/Taxes", isDirectory: true)
        let (images, documents) = ComposerDrop.classify([rtfd, folder, URL(fileURLWithPath: "/tmp/cat.png")])
        XCTAssertEqual(images.map(\.lastPathComponent), ["cat.png"])
        XCTAssertEqual(documents.map(\.lastPathComponent), ["Letter.rtfd"])
        XCTAssertEqual(ComposerFiles.split(documents).readable, documents)
    }

    // MARK: Adding

    func testAddedAndAlreadyThereFilesBothGetAChip() {
        let outcomes: [MyFiles.AddOutcome] = [.added("a"), .duplicate("b"), .refused(name: "big.pdf", .tooLarge), .added("a")]
        XCTAssertEqual(ComposerFiles.added(outcomes, to: ["z"]), ["z", "a", "b"])
        XCTAssertEqual(ComposerFiles.added([], to: []), [])
    }

    func testOneCalmLineForWhatWasntAdded() {
        XCTAssertNil(ComposerFiles.notice(unreadable: [], outcomes: [.added("a")]))
        XCTAssertEqual(
            ComposerFiles.notice(unreadable: [URL(fileURLWithPath: "/tmp/song.mp3")], outcomes: []),
            "Almanac can’t read “song.mp3”. It reads PDFs, Word documents, text, Markdown, RTF, web pages and EPUB books.")
        XCTAssertEqual(
            ComposerFiles.notice(unreadable: [], outcomes: [.refused(name: "Scan.pdf", .locked)]), "“Scan.pdf” is protected with a password.")
        XCTAssertEqual(
            ComposerFiles.notice(unreadable: [URL(fileURLWithPath: "/tmp/a.mp3"), URL(fileURLWithPath: "/tmp/b.zip")], outcomes: []),
            "Almanac can’t read these 2 files. It reads PDFs, Word documents, text, Markdown, RTF, web pages and EPUB books.")
        XCTAssertEqual(
            ComposerFiles.notice(unreadable: [URL(fileURLWithPath: "/tmp/a.mp3")], outcomes: [.refused(name: "e.txt", .empty)]),
            "2 files weren’t added to My files.")
    }

    func testTheChipNamesTheFileAndShowsReading() {
        let reading = file("Apartment lease", name: "Lease.pdf", status: .indexing)
        XCTAssertEqual(ComposerFiles.title(reading), "Added to My files: Lease.pdf")
        XCTAssertEqual(ComposerFiles.detail(reading, progress: MyFileProgress(done: 3, total: 12)), "Reading… 3 of 12 pages")
        XCTAssertEqual(ComposerFiles.detail(reading, progress: nil), "Reading…")
        XCTAssertNil(ComposerFiles.detail(file("Apartment lease", name: "Lease.pdf"), progress: nil))
        let failed = file("Scan", name: "Scan.pdf", status: .failed, note: "No text Almanac can read")
        XCTAssertEqual(ComposerFiles.detail(failed, progress: nil), "No text Almanac can read")
    }

    // MARK: The question's hint

    func testTheHintNamesTheFilesAsSearchShowsThem() {
        XCTAssertEqual(
            ComposerFiles.hint([file("Apartment lease", name: "Lease.pdf")]),
            "(The user just added this file to My files: “Apartment lease”. Search and read it first.)")
        let two = ComposerFiles.hint([file("Apartment lease", name: "Lease.pdf"), file("Receipt", name: "Receipt.pdf", status: .indexing)])
        XCTAssertEqual(
            two,
            "(The user just added these files to My files: “Apartment lease”, “Receipt”. Search and read them first.)"
                + " (Almanac is still reading some of them, so search may not find everything yet.)")
        XCTAssertNil(ComposerFiles.hint([]))
        XCTAssertNil(ComposerFiles.hint([file("Scan", name: "Scan.pdf", status: .failed)]), "a file that couldn't be read isn't pointed at")
        XCTAssertFalse(ComposerFiles.hint([file("Apartment lease", name: "Lease.pdf")])?.contains("\n") ?? true, "one line")
    }

    @MainActor
    func testADroppedDocumentIsAddedAndTheQuestionPointsAtIt() async throws {
        let dir = try MyFilesFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let copies = dir.appendingPathComponent("my-files", isDirectory: true)
        let pages = dir.appendingPathComponent("pages", isDirectory: true)
        for folder in [copies, pages] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let lease = dir.appendingPathComponent("Apartment lease.md")
        try Data("# Lease\n\nOne cat is allowed. Rent is due on the first of the month.".utf8).write(to: lease)
        let song = dir.appendingPathComponent("song.mp3")
        try Data([0, 1, 2]).write(to: song)
        let photo = dir.appendingPathComponent("cat.png")

        let (images, documents) = ComposerDrop.classify([lease, song, photo])
        XCTAssertEqual(images, [photo])
        let (readable, unreadable) = ComposerFiles.split(documents)
        XCTAssertEqual(readable, [lease])
        XCTAssertEqual(unreadable, [song])

        let library = MyFiles(store: try MyFilesStore.inMemory(), directory: copies, pages: pages, recognizer: nil)
        let outcomes = await library.importFiles(readable)
        let ids = ComposerFiles.added(outcomes, to: [])
        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(ComposerFiles.notice(unreadable: unreadable, outcomes: outcomes), MyFileRefusal.unsupported.message(name: "song.mp3"))

        let added = ids.compactMap { library.file(id: $0) }
        XCTAssertEqual(added.map(\.originalName), ["Apartment lease.md"])
        let hint = try XCTUnwrap(ComposerFiles.hint(added))
        XCTAssertTrue(hint.hasPrefix("(The user just added this file to My files: “Apartment lease”."), hint)

        // The same file dropped again points at the copy already there.
        let again = await library.importFiles([lease])
        XCTAssertEqual(ComposerFiles.added(again, to: ids), ids)
    }
}
