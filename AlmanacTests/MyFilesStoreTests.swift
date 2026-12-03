import CryptoKit
import XCTest

@testable import Almanac

/// Adding the user's own files: Almanac's copy and its permissions, what is turned away, the
/// database, duplicates, removing, and reading files again after a relaunch.
final class MyFilesStoreTests: XCTestCase {
    private var dir: URL!
    private var source: URL!

    override func setUpWithError() throws {
        dir = try MyFilesFixtures.temporaryDirectory()
        source = try MyFilesFixtures.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: source)
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = source.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func permissions(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    @MainActor
    private func makeLibrary() throws -> MyFiles {
        MyFiles(store: try MyFilesStore.inMemory(), directory: dir, pages: source, recognizer: nil)
    }

    /// Waits for every file to finish being read.
    @MainActor
    private func settle(_ files: MyFiles) async throws {
        for _ in 0..<500 where files.files.contains(where: { $0.status == .indexing }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(files.files.contains { $0.status == .indexing })
    }

    // MARK: Copying

    func testCopyIsPrivateAndHashed() throws {
        let original = try write("Notes.txt", "Pick up the bike on Friday.")
        let copy = try MyFileImporter(directory: dir).copy(original)
        XCTAssertEqual(copy.kind, .text)
        XCTAssertEqual(copy.bytes, 27)
        XCTAssertEqual(copy.url.lastPathComponent, "\(copy.id).txt")
        XCTAssertNotNil(UUID(uuidString: copy.id))
        XCTAssertEqual(copy.url.deletingLastPathComponent().path, dir.path)
        XCTAssertEqual(try permissions(copy.url), 0o600)
        let expected = SHA256.hash(data: Data("Pick up the bike on Friday.".utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(copy.sha256, expected)
        XCTAssertEqual(try String(contentsOf: copy.url, encoding: .utf8), "Pick up the bike on Friday.")
        let again = try MyFileImporter(directory: dir).copy(original)
        XCTAssertEqual(again.sha256, copy.sha256)
        XCTAssertNotEqual(again.id, copy.id)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains { $0.hasSuffix(".partial") })
    }

    func testSymlinksAreFollowedAndTheRealFileCopied() throws {
        let real = try write("real.md", "# Plan\nThe real contents.")
        let link = source.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let copy = try MyFileImporter(directory: dir).copy(link)
        let attributes = try FileManager.default.attributesOfItem(atPath: copy.url.path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular, "a copy, not a link")
        XCTAssertEqual(try String(contentsOf: copy.url, encoding: .utf8), "# Plan\nThe real contents.")
        // The original can go: Almanac never reads it again.
        try FileManager.default.removeItem(at: real)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.url.path))
    }

    func testWhatIsTurnedAway() throws {
        let importer = MyFileImporter(directory: dir, maxBytes: 100)
        func refusal(_ url: URL) -> MyFileRefusal? {
            do {
                _ = try importer.copy(url)
                return nil
            } catch {
                return error as? MyFileRefusal
            }
        }
        let folder = source.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(refusal(folder), .folder)
        XCTAssertEqual(refusal(try write("movie.mov", "not really")), .unsupported)
        XCTAssertEqual(refusal(try write("empty.txt", "")), .empty)
        XCTAssertEqual(refusal(try write("big.txt", String(repeating: "x", count: 101))), .tooLarge)
        let binary = source.appendingPathComponent("binary.pdf")
        try Data([0, 1, 2, 3, 0, 0]).write(to: binary)
        XCTAssertEqual(refusal(binary), .unsupported)
        XCTAssertEqual(refusal(source.appendingPathComponent("missing.txt")), .unreadable)
        // A dangling link has nothing behind it.
        let dangling = source.appendingPathComponent("gone.txt")
        try FileManager.default.createSymbolicLink(
            at: dangling, withDestinationURL: source.appendingPathComponent("nowhere.txt"))
        XCTAssertEqual(refusal(dangling), .unreadable)
        // Nothing half-copied is left behind.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
        for reason in [MyFileRefusal.unsupported, .folder, .tooLarge, .empty, .unreadable, .locked, .noText] {
            XCTAssertTrue(reason.message(name: "x.mov").contains("x.mov"))
        }
    }

    func testRichTextPackageGivesItsText() throws {
        let package = source.appendingPathComponent("Letter.rtfd", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try MyFilesFixtures.writeAttributed("Inside the package.", type: .rtf, to: package.appendingPathComponent("TXT.rtf"))
        let copy = try MyFileImporter(directory: dir).copy(package)
        XCTAssertEqual(copy.kind, .rtf)
        XCTAssertEqual(copy.url.pathExtension, "rtf")
    }

    // MARK: Database

    func testStoreSearchesWithStemming() throws {
        let store = try MyFilesStore.inMemory()
        let file = MyFile(
            id: UUID().uuidString, title: "Bike log", originalName: "Bike log.txt", kind: .text, byteSize: 10, sha256: "a",
            pageCount: nil, addedAt: Date(), status: .indexing)
        try store.insert(file)
        XCTAssertEqual(try store.file(sha256: "a")?.id, file.id)
        var same = file
        same.id = UUID().uuidString
        XCTAssertThrowsError(try store.insert(same), "one row per contents")
        let chunks = [
            MyFileChunk(page: nil, ordinal: 0, text: "I was running along the canal path."),
            MyFileChunk(page: nil, ordinal: 1, text: "The chain needs oil every few rides."),
        ]
        XCTAssertTrue(try store.finishIndexing(id: file.id, chunks: chunks, pageCount: nil, scanned: false, note: nil))
        XCTAssertEqual(try store.file(id: file.id)?.status, .ready)
        let runs = try store.matches("\"runs\"", limit: 10)
        XCTAssertEqual(runs.map(\.ordinal), [0], "Porter stemming: runs finds running")
        XCTAssertEqual(runs.first?.title, "Bike log")
        XCTAssertTrue(runs.first?.snippet.contains("<b>running</b>") == true, runs.first?.snippet ?? "")
        XCTAssertEqual(try store.chunks(fileID: file.id, ordinals: 0...5).map(\.ordinal), [0, 1])
        XCTAssertEqual(try store.chunkCount(fileID: file.id), 2)
        try store.delete(id: file.id)
        XCTAssertNil(try store.file(id: file.id))
        XCTAssertEqual(try store.matches("\"chain\"", limit: 10), [])
        XCTAssertFalse(try store.finishIndexing(id: file.id, chunks: chunks, pageCount: nil, scanned: false, note: nil))
        XCTAssertEqual(try store.chunkCount(fileID: file.id), 0, "a file removed while it was read stays removed")
    }

    func testPaths() {
        let id = UUID().uuidString
        XCTAssertEqual(MyFilePath("\(id)#p12"), MyFilePath(fileID: id, anchor: .page(12)))
        XCTAssertEqual(MyFilePath("\(id)#s0")?.anchor, .section(0))
        XCTAssertEqual(MyFilePath(fileID: id, anchor: .page(3)).text, "\(id)#p3")
        XCTAssertEqual(MyFilePath("\(id)#p3")?.page, 3)
        XCTAssertNil(MyFilePath("\(id)#p0"))
        XCTAssertNil(MyFilePath("\(id)#x1"))
        XCTAssertNil(MyFilePath("../etc#p1"))
        XCTAssertNil(MyFilePath("A/Earth"))
        XCTAssertEqual(MyFile.title(fromFileName: "Apartment lease.pdf"), "Apartment lease")
        XCTAssertEqual(MyFile.title(fromFileName: ".pdf"), "Untitled")
    }

    func testRowDetails() {
        var file = MyFile(
            id: "x", title: "Manual", originalName: "Manual.pdf", kind: .pdf, byteSize: 2_100_000, sha256: "s", pageCount: 80,
            addedAt: Date(), status: .indexing)
        XCTAssertEqual(file.detail(progress: MyFileProgress(done: 12, total: 80)), "Reading… 12 of 80 pages")
        XCTAssertEqual(file.detail(progress: nil), "Reading…")
        file.status = .ready
        XCTAssertEqual(file.detail(progress: nil), "PDF · 80 pages · \(Format.bytes(2_100_000))")
        file.scanned = true
        XCTAssertTrue(file.detail(progress: nil).hasPrefix("Scanned PDF · "))
        file.status = .failed
        file.note = MyFileRefusal.locked.rowNote
        XCTAssertEqual(file.detail(progress: nil), "Protected with a password")
    }

    // MARK: My files

    @MainActor
    func testAddReadsTheFileAndADuplicateHighlightsTheFirst() async throws {
        let files = try makeLibrary()
        let notes = try write("Garden notes.md", "# Garden\nSow the **peas** in March.")
        let first = await files.importFiles([notes])
        guard case .added(let id) = first.first else { return XCTFail("\(first)") }
        XCTAssertEqual(files.files.map(\.title), ["Garden notes"])
        XCTAssertEqual(files.highlighted, id)
        try await settle(files)
        XCTAssertEqual(files.file(id: id)?.status, .ready)
        XCTAssertEqual(try files.store.matches("\"peas\"", limit: 5).map(\.fileID), [id])

        files.highlighted = nil
        let copyElsewhere = try write("Same notes.md", "# Garden\nSow the **peas** in March.")
        let second = await files.importFiles([copyElsewhere])
        XCTAssertEqual(second, [.duplicate(id)])
        XCTAssertEqual(files.highlighted, id)
        XCTAssertEqual(files.files.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1, "the duplicate copy is deleted")
    }

    @MainActor
    func testRefusalsLeaveOneCalmLineEach() async throws {
        let files = try makeLibrary()
        let outcomes = await files.importFiles([try write("clip.mov", "x"), try write("empty.txt", "")])
        XCTAssertEqual(outcomes, [.refused(name: "clip.mov", .unsupported), .refused(name: "empty.txt", .empty)])
        XCTAssertEqual(files.notices.count, 2)
        XCTAssertTrue(files.files.isEmpty)
    }

    @MainActor
    func testFilesWithoutTextFail() async throws {
        let files = try makeLibrary()
        let blank = try write("blank.txt", "   \n\n   ")
        guard case .added(let id) = await files.importFiles([blank]).first else { return XCTFail() }
        try await settle(files)
        XCTAssertEqual(files.file(id: id)?.status, .failed)
        XCTAssertEqual(files.file(id: id)?.note, MyFileRefusal.noText.rowNote)
    }

    @MainActor
    func testRemoveDeletesTheCopyAndItsText() async throws {
        let files = try makeLibrary()
        guard case .added(let id) = await files.importFiles([try write("a.txt", "Alpha bravo charlie delta.")]).first
        else { return XCTFail() }
        try await settle(files)
        files.remove(id: id)
        XCTAssertTrue(files.files.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
        XCTAssertEqual(try files.store.chunkCount(fileID: id), 0)
        XCTAssertNil(try files.store.file(id: id))
    }

    @MainActor
    func testRelaunchReadsUnfinishedFilesAgainAndTidiesStrayCopies() async throws {
        let store = try MyFilesStore.inMemory()
        let copy = try MyFileImporter(directory: dir).copy(try write("Trip.txt", "Train at nine, ferry at noon."))
        try store.insert(
            MyFile(
                id: copy.id, title: "Trip", originalName: "Trip.txt", kind: .text, byteSize: copy.bytes, sha256: copy.sha256,
                pageCount: nil, addedAt: Date(), status: .indexing))
        let stray = dir.appendingPathComponent("\(UUID().uuidString).pdf")
        try Data("left over".utf8).write(to: stray)
        let files = MyFiles(store: store, directory: dir, pages: source, recognizer: nil)
        files.resumeIndexing()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path))
        try await settle(files)
        XCTAssertEqual(files.file(id: copy.id)?.status, .ready)
        XCTAssertEqual(try store.matches("\"ferry\"", limit: 5).map(\.fileID), [copy.id])
    }
}
