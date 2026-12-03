import XCTest

@testable import Almanac

/// Searching several archives at once has to give exactly what searching them one after
/// another gives, in the same order, with no more than `width` searches running at a time.
final class LibraryFanOutTests: XCTestCase {
    func testResultsComeBackInIndexOrder() {
        let out = ArchiveFanOut(width: 4).map(40) { i -> Int in
            usleep(useconds_t((i * 7919) % 5) * 200)
            return i * i
        }
        XCTAssertEqual(out.count, 40)
        XCTAssertEqual(out.compactMap { $0 }, (0..<40).map { $0 * $0 })
        XCTAssertEqual(ArchiveFanOut(width: 4).map(0) { $0 }, [])
        XCTAssertEqual(ArchiveFanOut.serial.map(3) { $0 }, [0, 1, 2])
    }

    func testNoMoreThanWidthRunAtOnce() {
        for width in [1, 2, 3, ArchiveFanOut.maxWidth] {
            let probe = InFlightProbe()
            let out = ArchiveFanOut(width: width).map(24) { i -> Int in
                probe.enter()
                usleep(2_000)
                probe.leave()
                return i
            }
            XCTAssertEqual(out.count, 24)
            XCTAssertEqual(out.compactMap { $0 }, Array(0..<24))
            XCTAssertLessThanOrEqual(probe.maxInFlight, width, "width \(width)")
            XCTAssertEqual(probe.started, 24)
        }
    }

    func testStandardWidthIsBounded() {
        XCTAssertGreaterThanOrEqual(ArchiveFanOut.standard.width, 1)
        XCTAssertLessThanOrEqual(ArchiveFanOut.standard.width, ArchiveFanOut.maxWidth)
        XCTAssertLessThanOrEqual(ArchiveFanOut.standard.width, ProcessInfo.processInfo.activeProcessorCount)
    }

    func testCancelledCallerStartsNothing() async {
        for width in [1, 4] {
            let probe = InFlightProbe()
            let out = await Task.detached {
                withUnsafeCurrentTask { $0?.cancel() }
                return ArchiveFanOut(width: width).map(10) { i -> Int in
                    probe.enter()
                    probe.leave()
                    return i
                }
            }.value
            XCTAssertEqual(out.count, 10)
            XCTAssertTrue(out.allSatisfy { $0 == nil }, "width \(width)")
            XCTAssertEqual(probe.started, 0, "width \(width)")
        }
    }

    // MARK: - On the fixture

    /// The fixture opened under 12 ids, with an id that isn't open in the middle: every archive
    /// gives the same hits with the same scores, so only archive order breaks ties and any
    /// reordering would show.
    private func openFixtureTwelveTimes() throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appendingPathComponent("fixtures/wikipedia_en_ray-charles_mini.zim")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: fixture.path), "fixture missing")
        var ids: [String] = []
        for i in 0..<12 {
            let id = "fan-out-\(i)"
            try AlmanacZimLibrary.shared().openPath(fixture.path, archiveID: id)
            ids.append(id)
        }
        let opened = ids
        addTeardownBlock { for id in opened { AlmanacZimLibrary.shared().closeArchiveID(id) } }
        ids.insert("fan-out-missing", at: 5)
        return ids
    }

    private let queries = [
        "", "   ", "Ray Charles", "georgia on my mind", "how did Ray Charles go blind", "piano", "soul music",
        "Hit the Road Jack", "what instruments did he play", "the", "zzqxv nothing matches", "Atlantic Records",
        "Ray Charles albums 1960s", "blind", "Quincy Jones", "jazz", "country and western", "heroin", "Grammy",
        "Albany Georgia",
    ]

    func testParallelSearchMatchesSerialExactly() throws {
        let ids = try openFixtureTwelveTimes()
        let serial = LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: ids, fanOut: .serial)
        let parallel = LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: ids, fanOut: ArchiveFanOut(width: 4))
        var found = 0
        for query in queries {
            for limit in [5, 30] {
                let expected = serial.search(query, limit: limit)
                XCTAssertEqual(parallel.search(query, limit: limit), expected, "search “\(query)” limit \(limit)")
                XCTAssertEqual(parallel.find(query, limit: limit), serial.find(query, limit: limit), "find “\(query)” limit \(limit)")
                found += expected.count
            }
        }
        XCTAssertGreaterThan(found, 0)
        XCTAssertEqual(parallel.search("", limit: 8), [])
        XCTAssertEqual(parallel.find("   ", limit: 8), [])
        // Hits come from several archives, in archive order within a rank.
        let hits = parallel.search("Ray Charles", limit: 30)
        XCTAssertEqual(Array(hits.prefix(3).map(\.archiveID)), ["fan-out-0", "fan-out-1", "fan-out-2"])
        XCTAssertFalse(hits.contains { $0.archiveID == "fan-out-missing" })
    }

    func testParallelSearchIsDeterministic() throws {
        let ids = try openFixtureTwelveTimes()
        let reader = LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: ids, fanOut: ArchiveFanOut(width: 6))
        for query in ["how did Ray Charles go blind", "georgia on my mind"] {
            let first = reader.find(query, limit: 8)
            XCTAssertFalse(first.isEmpty, query)
            for round in 0..<30 {
                XCTAssertEqual(reader.find(query, limit: 8), first, "“\(query)” round \(round)")
            }
        }
    }

    /// Prints timings for whoever runs the tests; asserts nothing, so a busy machine can't fail it.
    func testSearchTiming() throws {
        let ids = try openFixtureTwelveTimes().filter { $0 != "fan-out-missing" }
        let serial = LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: ids, fanOut: .serial)
        let parallel = LibraryReader(zim: AlmanacZimLibrary.shared(), archiveIDs: ids)
        _ = parallel.find(queries[4], limit: 6)
        func ms(_ reader: LibraryReader) -> Int {
            let start = Date()
            for query in queries { _ = reader.find(query, limit: 6) }
            return Int(Date().timeIntervalSince(start) * 1000)
        }
        let (s, p) = (ms(serial), ms(parallel))
        print("SEARCH-TIMING archives=\(ids.count) queries=\(queries.count) width=\(parallel.fanOut.width) serial=\(s)ms parallel=\(p)ms")
    }
}

/// Counts pieces of work running at once.
private final class InFlightProbe: @unchecked Sendable {
    // Every access holds the lock.
    private let lock = NSLock()
    private var current = 0
    private var maxSeen = 0
    private var count = 0

    func enter() {
        lock.withLock {
            current += 1
            count += 1
            maxSeen = max(maxSeen, current)
        }
    }

    func leave() { lock.withLock { current -= 1 } }

    var maxInFlight: Int { lock.withLock { maxSeen } }
    var started: Int { lock.withLock { count } }
}
