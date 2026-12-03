import XCTest

@testable import Almanac

/// Downloads as people see them: a Library item made of several files is one row with one
/// progress, one state and one set of controls, never a row per file.
@MainActor
final class ItemDownloadTests: XCTestCase {
    private let catalog = CatalogStore.bundled()

    private func item(_ id: String) throws -> CatalogLibraryItem {
        try XCTUnwrap(catalog.library.first { $0.id == id })
    }

    private func file(_ item: CatalogLibraryItem, _ index: Int, state: DownloadGroup.State = .running, done: Int64 = 0)
        throws -> DownloadGroup
    {
        let member = try XCTUnwrap(item.members?[index])
        var g = DownloadGroup(id: item.groupID(for: member), label: item.name, totalBytes: member.bytes)
        g.inFlightBytes = done
        g.state = state
        return g
    }

    private func here(_ item: CatalogLibraryItem, first count: Int) -> (CatalogZimVariant) -> Bool {
        let present = Set((item.members ?? []).prefix(count).map(\.filePrefix))
        return { present.contains($0.filePrefix) }
    }

    func testTwelveFilesAreOneRow() throws {
        let qa = try item("practical-qa")
        let members = try XCTUnwrap(qa.members)
        XCTAssertEqual(members.count, 12)
        // Files 1 and 2 are here, file 3 is half way.
        let third = try file(qa, 2, done: members[2].bytes / 2)
        let items = ItemDownload.items([third], catalog: catalog, existing: here(qa, first: 2))
        XCTAssertEqual(items.count, 1)
        let row = try XCTUnwrap(items.first)
        XCTAssertEqual(row.id, "practical-qa")
        XCTAssertEqual(row.title, "Practical Q&A")
        XCTAssertEqual(row.state, .running)
        XCTAssertEqual(row.totalBytes, qa.bytes)
        XCTAssertEqual(row.downloadedBytes, members[0].bytes + members[1].bytes + members[2].bytes / 2)
        XCTAssertEqual(row.fileIndex, 3)
        XCTAssertEqual(row.fileCount, 12)
        XCTAssertEqual(row.groupIDs, [third.id])
        XCTAssertTrue(row.statusText.hasSuffix(" · File 3 of 12"), row.statusText)
        XCTAssertEqual(row.group.id, third.id, "the controls act on the file that's going")
    }

    func testBetweenTwoFilesItKeepsGoing() throws {
        let books = try item("classic-books")
        // The first file just finished (its download lingers as done); the second hasn't started.
        let first = try file(books, 0, state: .done)
        let row = try XCTUnwrap(ItemDownload.items([first], catalog: catalog, existing: here(books, first: 1)).first)
        XCTAssertEqual(row.state, .running)
        XCTAssertEqual(row.fileIndex, 2)
        XCTAssertEqual(row.downloadedBytes, books.members?[0].bytes)
        XCTAssertTrue(row.groupIDs.isEmpty)
        // Once every file is here it's done.
        let last = try file(books, 1, state: .done)
        let finished = try XCTUnwrap(ItemDownload.items([first, last], catalog: catalog, existing: here(books, first: 2)).first)
        XCTAssertEqual(finished.state, .done)
        XCTAssertEqual(finished.fraction, 1)
        XCTAssertEqual(finished.fileIndex, 2, "never past the last file")
    }

    func testMixedStatesReadAsOne() throws {
        let books = try item("classic-books")
        var failed = try file(books, 0, state: .failed, done: 10)
        failed.error = "The download was damaged. Try again."
        let paused = try file(books, 1, state: .paused, done: 20)
        let row = try XCTUnwrap(ItemDownload.items([paused, failed], catalog: catalog, existing: { _ in false }).first)
        XCTAssertEqual(row.state, .failed)
        XCTAssertEqual(row.error, failed.error)
        XCTAssertEqual(row.groupIDs.first, failed.id, "Retry acts on the file that failed")
        XCTAssertEqual(Set(row.groupIDs), [failed.id, paused.id], "Cancel acts on every file")
        XCTAssertEqual(row.statusText, failed.error)

        var waiting = try file(books, 1, state: .waiting, done: 20)
        waiting.note = "Waiting for connection"
        let going = try XCTUnwrap(ItemDownload.items([failed, waiting], catalog: catalog, existing: { _ in false }).first)
        XCTAssertEqual(going.state, .waiting)
        XCTAssertEqual(going.note, "Waiting for connection")

        let pausedOnly = try XCTUnwrap(ItemDownload.items([paused], catalog: catalog, existing: here(books, first: 1)).first)
        XCTAssertEqual(pausedOnly.state, .paused)
        XCTAssertTrue(pausedOnly.statusText.hasPrefix("Paused · "), pausedOnly.statusText)
        XCTAssertTrue(pausedOnly.statusText.hasSuffix("File 2 of 2"), pausedOnly.statusText)
    }

    func testCheckingAFileKeepsTheBarOnTheWholeItem() throws {
        let books = try item("classic-books")
        var checking = try file(books, 1, state: .verifying, done: books.members?[1].bytes ?? 0)
        checking.verifiedFraction = 0.4
        let row = try XCTUnwrap(ItemDownload.items([checking], catalog: catalog, existing: here(books, first: 1)).first)
        XCTAssertEqual(row.state, .verifying)
        XCTAssertEqual(row.barFraction, 1, accuracy: 0.0001)
        XCTAssertEqual(row.group.barFraction, row.barFraction, accuracy: 0.0001, "the percentage matches the bar")
        XCTAssertEqual(row.statusText, "Verifying file 2 of 2…")
        // A single file shows its own check.
        var wiki = DownloadGroup(id: "wikimed", label: "WikiMed", totalBytes: 1_000)
        wiki.state = .verifying
        wiki.verifiedFraction = 0.4
        let single = try XCTUnwrap(ItemDownload.items([wiki], catalog: catalog, existing: { _ in false }).first)
        XCTAssertEqual(single.barFraction, 0.4)
        XCTAssertEqual(single.statusText, "Verifying… 40%")
    }

    func testNeverMoreThanAllOfIt() throws {
        let books = try item("classic-books")
        let member = try XCTUnwrap(books.members?[0])
        // Kiwix's exact size is a little smaller than the catalog's, and progress overshoots it.
        var g = DownloadGroup(id: books.groupID(for: member), label: books.name, totalBytes: member.bytes - 1_000)
        g.completedBytes = member.bytes * 3
        let row = try XCTUnwrap(ItemDownload.items([g], catalog: catalog, existing: { _ in true }).first)
        XCTAssertLessThanOrEqual(row.downloadedBytes, row.totalBytes)
        XCTAssertLessThanOrEqual(row.fraction, 1)

        var unknown = DownloadGroup(id: "elsewhere", label: "A file", totalBytes: 0)
        unknown.inFlightBytes = 5_000
        let odd = try XCTUnwrap(ItemDownload.items([unknown], catalog: catalog, existing: { _ in false }).first)
        XCTAssertEqual(odd.id, "elsewhere", "a download the catalog doesn't know keeps its own row")
        XCTAssertEqual(odd.fraction, 0, "no total, no fraction")
        XCTAssertFalse(odd.fraction.isNaN)
        var negative = DownloadGroup(id: "wikivoyage", label: "Wikivoyage", totalBytes: 100)
        negative.inFlightBytes = -50
        XCTAssertEqual(ItemDownload.items([negative], catalog: catalog, existing: { _ in false }).first?.fraction, 0)
    }

    func testEachThingKeepsItsOwnRowInOrder() throws {
        let model = catalog.models[0]
        let qa = try item("practical-qa")
        let wiki = try item("wikipedia")
        let text = try XCTUnwrap(wiki.chooseOne?["text"])
        let first = try file(qa, 0)
        let groups = [
            DownloadGroup(id: model.id, label: model.name, totalBytes: model.bytes),
            first,
            DownloadGroup(id: wiki.groupID(for: text), label: "Wikipedia (Text only)", totalBytes: text.bytes),
            DownloadGroup(id: "map-world", label: "World map", totalBytes: 500),
        ]
        let items = ItemDownload.items(groups, catalog: catalog, existing: { _ in false })
        XCTAssertEqual(items.map(\.id), [model.id, "practical-qa", "wikipedia", "map-world"])
        XCTAssertEqual(items.map(\.title), [model.name, "Practical Q&A", "Wikipedia (Text only)", "World map"])
        XCTAssertEqual(items.map(\.fileCount), [nil, 12, nil, nil])
    }

    // MARK: The sidebar

    func testSidebarCountsItemsNotFiles() throws {
        let qa = try item("practical-qa")
        let books = try item("classic-books")
        let done = try file(qa, 0, state: .done)
        let next = try file(qa, 1, done: 100)
        let items = ItemDownload.items([done, next], catalog: catalog, existing: here(qa, first: 1))
        let one = try XCTUnwrap(DownloadActivity.summary(items, timeLeft: nil))
        XCTAssertEqual(one.title, "Downloading Practical Q&A")
        XCTAssertTrue(one.detail.hasSuffix(" · Estimating time…"), one.detail)
        XCTAssertEqual(one.groupIDs, [next.id])
        let timed = try XCTUnwrap(DownloadActivity.summary(items, timeLeft: "About 20 min left"))
        XCTAssertTrue(timed.detail.hasSuffix(" · About 20 min left"), timed.detail)
        XCTAssertEqual(timed.fraction, items[0].fraction, accuracy: 0.0001)

        let other = try file(books, 0)
        let two = ItemDownload.items([done, next, other], catalog: catalog, existing: here(qa, first: 1))
        XCTAssertEqual(DownloadActivity.summary(two, timeLeft: nil)?.title, "Downloading 2 items")
    }

    func testSidebarShowsAFailedItemByName() throws {
        let books = try item("classic-books")
        var failed = try file(books, 1, state: .failed)
        failed.error = "This file isn't available right now."
        let items = ItemDownload.items([failed], catalog: catalog, existing: here(books, first: 1))
        let summary = try XCTUnwrap(DownloadActivity.summary(items, timeLeft: nil))
        XCTAssertTrue(summary.failed)
        XCTAssertEqual(summary.detail, "Technology and farming books · This file isn't available right now.")
        XCTAssertEqual(summary.groupIDs, [failed.id])

        let second = try file(books, 1, state: .paused, done: 10)
        let paused = ItemDownload.items([second], catalog: catalog, existing: here(books, first: 1))
        let held = try XCTUnwrap(DownloadActivity.summary(paused, timeLeft: nil))
        XCTAssertTrue(held.paused)
        XCTAssertEqual(held.title, "Technology and farming books")
        XCTAssertNil(DownloadActivity.summary([], timeLeft: nil))
    }

    func testTimeLeftCoversTheWholeItem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = DownloadManager(recordsURL: dir.appendingPathComponent("active.json"), stagingDirectory: dir)
        let books = try item("classic-books")
        let activity = DownloadActivity(
            downloads: manager, catalog: catalog, existing: { _ in false }, speed: nil, save: { _ in })
        // The smaller second file alone would be done in minutes; the whole item takes far longer.
        var g = try file(books, 1)
        let start = Date(timeIntervalSince1970: 3_000_000)
        for t in 0...20 {
            g.inFlightBytes = Int64(t) * 10_000_000
            activity.update([g], at: start.addingTimeInterval(Double(t)))
        }
        // 13 GB at 10 MB/s: about 21 minutes.
        XCTAssertEqual(activity.timeLeft, "About 20 min left")
        XCTAssertEqual(activity.items.map(\.id), ["classic-books"])
        XCTAssertEqual(activity.item("classic-books")?.fileIndex, 1)
    }
}
