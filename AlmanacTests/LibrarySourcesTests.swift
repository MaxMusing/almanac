import XCTest

@testable import Almanac

/// Where each installed Library file came from, kept after its download is done.
final class LibrarySourcesTests: XCTestCase {
    private var library: URL!
    private let digest = String(repeating: "ab", count: 32)

    override func setUpWithError() throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-sources-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: library)
    }

    func testRemembersAValidSourceByFileName() {
        let url = URL(string: "https://download.kiwix.org/zim/wikipedia/wikipedia_en_100_full_2026-11.zim")!
        LibrarySourceStore.remember(
            LibrarySource(url: url, sha256: digest.uppercased(), bytes: 42), forFile: "wikipedia_en_100_full_2026-11.zim", library: library)
        let loaded = LibrarySourceStore.load(library: library)
        XCTAssertEqual(loaded["wikipedia_en_100_full_2026-11.zim"], LibrarySource(url: url, sha256: digest, bytes: 42))
    }

    func testIgnoresSourcesADownloadCouldNotHave() {
        let name = "wikimed_en_all_nopic_2026-10.zim"
        let cases: [(URL, String, String)] = [
            (URL(string: "https://example.com/\(name)")!, digest, name),  // not kiwix.org
            (URL(string: "http://download.kiwix.org/\(name)")!, digest, name),  // not https
            (URL(string: "https://download.kiwix.org/other.zim")!, digest, name),  // another file
            (URL(string: "https://download.kiwix.org/\(name)")!, "not-a-hash", name),
            (URL(string: "https://download.kiwix.org/a%2F..%2Fb.zim")!, digest, "a/../b.zim"),
        ]
        for (url, sha, file) in cases {
            LibrarySourceStore.remember(LibrarySource(url: url, sha256: sha), forFile: file, library: library)
        }
        XCTAssertTrue(LibrarySourceStore.load(library: library).isEmpty)
    }

    func testAHandEditedEntryIsDroppedOnLoad() throws {
        let json = #"{"x.zim": {"url": "https://evil.example/x.zim", "sha256": "\#(digest)"}}"#
        try Data(json.utf8).write(to: LibrarySourceStore.url(in: library))
        XCTAssertTrue(LibrarySourceStore.load(library: library).isEmpty)
    }
}
