import CryptoKit
import XCTest
import os

@testable import Almanac

/// Answers requests from a closure instead of the network.
final class StubURLProtocol: URLProtocol {
    struct Reply {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
        /// Sent after `body`, as a dropped connection would be.
        var error: Error?
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> Reply)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset(_ handler: @escaping (URLRequest) -> Reply) {
        lock.withLock {
            self.handler = handler
            requests = []
        }
    }

    static var seen: [URLRequest] { lock.withLock { requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.lock.withLock {
            Self.requests.append(request)
            return Self.handler
        }
        guard let reply = handler?(request), let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        if let error = reply.error {
            // A real connection drops some time after the bytes before it arrived. Failing in the
            // same breath lets URLSession end the task before it hands those bytes to the delegate.
            let loader = Unchecked(value: self)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                let stub = loader.value
                guard !stub.stopped.withLock({ $0 }) else { return }
                stub.client?.urlProtocol(stub, didFailWithError: error)
            }
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private let stopped = OSAllocatedUnfairLock(initialState: false)

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }
}

/// Hands a URLProtocol to the delayed failure; URLProtocol calls its client from any thread.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
}

final class RangeDownloaderTests: XCTestCase {
    private var dir: URL!
    private var downloader: RangeDownloader!
    private let url = URL(string: "https://example.org/files/big.zim")!
    private let body = Data((0..<1000).map { UInt8($0 % 251) })

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        downloader = RangeDownloader(configuration: config)
    }

    override func tearDownWithError() throws {
        downloader.session.invalidateAndCancel()
        try? FileManager.default.removeItem(at: dir)
    }

    private var destination: URL { dir.appendingPathComponent("big.zim") }
    private var sha: String { SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined() }

    /// Serves `body`, honouring Range like a real server.
    private func rangeServer(etag: String = "\"v1\"") -> (URLRequest) -> StubURLProtocol.Reply {
        let body = body
        return { request in
            guard let range = request.value(forHTTPHeaderField: "Range"),
                let start = Int(range.dropFirst("bytes=".count).dropLast())
            else {
                return .init(status: 200, headers: ["Content-Length": "\(body.count)", "ETag": etag], body: body)
            }
            return .init(
                status: 206,
                headers: [
                    "Content-Range": "bytes \(start)-\(body.count - 1)/\(body.count)",
                    "Content-Length": "\(body.count - start)", "ETag": etag,
                ],
                body: body.subdata(in: start..<body.count))
        }
    }

    private func writePartial(_ data: Data, info: PartialDownloadInfo) throws {
        try data.write(to: RangeDownloader.partialURL(for: destination))
        try RangeDownloader.writeSidecar(info, to: RangeDownloader.sidecarURL(for: destination))
    }

    func testResumesPartialWithRangeHeader() async throws {
        try writePartial(body.prefix(400), info: PartialDownloadInfo(url: url, expectedBytes: 1000, sha256: sha))
        StubURLProtocol.reset(rangeServer())

        let partial = try await downloader.fetch(url, to: destination, exactBytes: 1000, sha256: sha) { _ in }

        XCTAssertEqual(StubURLProtocol.seen.count, 1)
        XCTAssertEqual(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "Range"), "bytes=400-")
        // With a hash to check at the end, mirrors with different ETags may share a partial.
        XCTAssertNil(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "If-Range"))
        XCTAssertEqual(try Data(contentsOf: partial), body)
    }

    func testInterruptedTransferKeepsPartialAndContinues() async throws {
        let body = body
        StubURLProtocol.reset { _ in
            .init(
                // URLSession holds back the first 512 bytes to sniff the type and drops them if the
                // connection fails first, so the stub sends more than that before dropping.
                status: 200, headers: ["Content-Length": "\(body.count)", "Content-Type": "application/octet-stream"],
                body: body.prefix(600), error: URLError(.networkConnectionLost))
        }
        let reported = OSAllocatedUnfairLock<Int64>(initialState: -1)
        do {
            _ = try await downloader.fetch(url, to: destination, exactBytes: 1000, sha256: sha) { written in
                reported.withLock { $0 = written }
            }
            XCTFail("expected the dropped connection to throw")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
        let partial = RangeDownloader.partialURL(for: destination)
        // Every byte the downloader was handed is on disk, and that's what it last reported.
        XCTAssertEqual(reported.withLock { $0 }, RangeDownloader.fileSize(partial))
        XCTAssertEqual(RangeDownloader.fileSize(partial), 600)
        XCTAssertNotNil(RangeDownloader.readSidecar(RangeDownloader.sidecarURL(for: destination)))

        StubURLProtocol.reset(rangeServer())
        _ = try await downloader.fetch(url, to: destination, exactBytes: 1000, sha256: sha) { _ in }
        XCTAssertEqual(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "Range"), "bytes=600-")
        XCTAssertEqual(try Data(contentsOf: partial), body)
    }

    func testRestartsFromZeroWhenServerIgnoresRange() async throws {
        try writePartial(Data(repeating: 0xFF, count: 400), info: PartialDownloadInfo(url: url, expectedBytes: 1000, sha256: sha))
        let body = body
        StubURLProtocol.reset { _ in .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body) }

        let partial = try await downloader.fetch(url, to: destination, exactBytes: 1000, sha256: sha) { _ in }

        XCTAssertEqual(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "Range"), "bytes=400-")
        XCTAssertEqual(try Data(contentsOf: partial), body)
    }

    func testRestartsFromZeroWhenValidatorChanged() async throws {
        // No hash: If-Range carries the saved ETag, and a changed file comes back whole.
        var info = PartialDownloadInfo(url: url)
        info.etag = "\"old\""
        try writePartial(Data(repeating: 0xFF, count: 400), info: info)
        StubURLProtocol.reset { [body] request in
            if request.value(forHTTPHeaderField: "If-Range") == "\"new\"" { return .init(status: 500) }
            return .init(status: 200, headers: ["Content-Length": "\(body.count)", "ETag": "\"new\""], body: body)
        }

        let partial = try await downloader.fetch(url, to: destination, exactBytes: nil, sha256: nil) { _ in }

        XCTAssertEqual(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "If-Range"), "\"old\"")
        XCTAssertEqual(try Data(contentsOf: partial), body)
        XCTAssertEqual(RangeDownloader.readSidecar(RangeDownloader.sidecarURL(for: destination))?.etag, "\"new\"")
    }

    func testRestartsWhenServerFileSizeChanged() async throws {
        try writePartial(body.prefix(400), info: PartialDownloadInfo(url: url, expectedBytes: 1000, sha256: sha))
        let body = body
        StubURLProtocol.reset { request in
            if request.value(forHTTPHeaderField: "Range") != nil {
                // A different file behind the same URL: its total doesn't match.
                return .init(status: 206, headers: ["Content-Range": "bytes 400-1999/2000"], body: Data(count: 1600))
            }
            return .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body)
        }

        let partial = try await downloader.fetch(url, to: destination, exactBytes: 1000, sha256: sha) { _ in }

        XCTAssertEqual(StubURLProtocol.seen.map { $0.value(forHTTPHeaderField: "Range") }, ["bytes=400-", nil])
        XCTAssertEqual(try Data(contentsOf: partial), body)
    }

    func testPartialForAnotherFileIsDiscarded() async throws {
        try writePartial(
            Data(repeating: 0xFF, count: 400),
            info: PartialDownloadInfo(url: URL(string: "https://example.org/files/older.zim")!, expectedBytes: 1000))
        StubURLProtocol.reset(rangeServer())

        let partial = try await downloader.fetch(url, to: destination, exactBytes: 1000, sha256: sha) { _ in }

        XCTAssertNil(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "Range"))
        XCTAssertEqual(try Data(contentsOf: partial), body)
    }

    func testPartialWithoutHashCarriesOnUnderAHash() async throws {
        // Started by an older version that had no hash for it: the bytes are kept and the hash
        // check at the end covers them.
        var info = PartialDownloadInfo(url: url)
        info.etag = "\"v1\""
        try writePartial(body.prefix(400), info: info)
        StubURLProtocol.reset(rangeServer())

        let partial = try await downloader.fetch(url, to: destination, exactBytes: 1000, sha256: sha) { _ in }

        XCTAssertEqual(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "Range"), "bytes=400-")
        XCTAssertNil(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "If-Range"))
        XCTAssertEqual(try Data(contentsOf: partial), body)
        XCTAssertEqual(RangeDownloader.readSidecar(RangeDownloader.sidecarURL(for: destination))?.sha256, sha)
    }

    func testCompletePartialNeedsNoRequest() async throws {
        try writePartial(body, info: PartialDownloadInfo(url: url, expectedBytes: 1000, sha256: sha))
        StubURLProtocol.reset(rangeServer())
        _ = try await downloader.fetch(url, to: destination, exactBytes: 1000, sha256: sha) { _ in }
        XCTAssertTrue(StubURLProtocol.seen.isEmpty)
    }

    func testResponseActions() {
        XCTAssertEqual(
            RangeDownloader.action(status: 206, contentRange: "bytes 400-999/1000", offset: 400, exactBytes: 1000, knownTotal: nil),
            .append)
        XCTAssertEqual(
            RangeDownloader.action(status: 206, contentRange: "bytes 0-999/1000", offset: 400, exactBytes: 1000, knownTotal: nil),
            .restartFresh)
        XCTAssertEqual(
            RangeDownloader.action(status: 206, contentRange: "bytes 400-999/1000", offset: 400, exactBytes: nil, knownTotal: 900),
            .restartFresh)
        XCTAssertEqual(RangeDownloader.action(status: 200, contentRange: nil, offset: 400, exactBytes: 1000, knownTotal: nil), .restart)
        XCTAssertEqual(
            RangeDownloader.action(status: 416, contentRange: nil, offset: 1000, exactBytes: 1000, knownTotal: nil), .alreadyComplete)
        XCTAssertEqual(RangeDownloader.action(status: 416, contentRange: nil, offset: 10, exactBytes: 1000, knownTotal: nil), .restartFresh)
        XCTAssertEqual(RangeDownloader.action(status: 404, contentRange: nil, offset: 0, exactBytes: nil, knownTotal: nil), .fail(404))
    }

    func testContentRangeParsing() {
        XCTAssertEqual(RangeDownloader.parseContentRange("bytes 100-199/1000")?.start, 100)
        XCTAssertEqual(RangeDownloader.parseContentRange("bytes 100-199/1000")?.total, 1000)
        XCTAssertNil(RangeDownloader.parseContentRange("bytes 100-199/*")?.total)
        XCTAssertNil(RangeDownloader.parseContentRange("items 1-2/3"))
        XCTAssertNil(RangeDownloader.parseContentRange(nil))
    }

    func testRequestHeaders() {
        var info = PartialDownloadInfo(url: url)
        XCTAssertNil(RangeDownloader.request(for: url, offset: 0, info: info).value(forHTTPHeaderField: "Range"))
        info.lastModified = "Mon, 23 Nov 2026 08:45:28 GMT"
        XCTAssertEqual(RangeDownloader.request(for: url, offset: 5, info: info).value(forHTTPHeaderField: "If-Range"), info.lastModified)
        info.etag = "W/\"weak\""
        // A weak ETag can't be used with If-Range; the date can.
        XCTAssertEqual(RangeDownloader.request(for: url, offset: 5, info: info).value(forHTTPHeaderField: "If-Range"), info.lastModified)
        info.etag = "\"strong\""
        XCTAssertEqual(RangeDownloader.request(for: url, offset: 5, info: info).value(forHTTPHeaderField: "If-Range"), "\"strong\"")
        info.sha256 = String(repeating: "a", count: 64)
        XCTAssertNil(RangeDownloader.request(for: url, offset: 5, info: info).value(forHTTPHeaderField: "If-Range"))
    }
}

final class DownloadManagerTests: XCTestCase {
    private var dir: URL!
    private var downloader: RangeDownloader!
    private var metadata: URLSession!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        downloader = RangeDownloader(configuration: config)
        metadata = URLSession(configuration: config)
    }

    override func tearDownWithError() throws {
        downloader.session.invalidateAndCancel()
        metadata.invalidateAndCancel()
        try? FileManager.default.removeItem(at: dir)
    }

    @MainActor private func manager() -> DownloadManager {
        DownloadManager(
            downloader: downloader, recordsURL: dir.appendingPathComponent("active.json"),
            stagingDirectory: dir.appendingPathComponent("downloads"), metadataSession: metadata)
    }

    @MainActor func testDownloadVerifiesAndMovesIntoPlace() async throws {
        let body = Data("hello, library".utf8)
        let sha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        StubURLProtocol.reset { _ in .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body) }
        let dest = dir.appendingPathComponent("file.bin")

        let url = try await manager().download(
            id: "f", label: "F", from: URL(string: "https://example.org/f")!, to: dest,
            expectedBytes: Int64(body.count), sha256: sha)

        XCTAssertEqual(try Data(contentsOf: url), body)
        XCTAssertFalse(FileManager.default.fileExists(atPath: RangeDownloader.partialURL(for: dest).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: RangeDownloader.sidecarURL(for: dest).path))
    }

    @MainActor func testDamagedDownloadIsDeleted() async throws {
        let body = Data("hello, library".utf8)
        StubURLProtocol.reset { _ in .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body) }
        let dest = dir.appendingPathComponent("file.bin")
        do {
            _ = try await manager().download(
                id: "f", label: "F", from: URL(string: "https://example.org/f")!, to: dest,
                expectedBytes: Int64(body.count), sha256: String(repeating: "0", count: 64))
            XCTFail("expected a checksum failure")
        } catch {
            XCTAssertEqual(error as? DownloadFailure, .damaged)
            XCTAssertEqual(DownloadManager.describe(error), "The download was damaged. Try again.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: RangeDownloader.partialURL(for: dest).path))
    }

    @MainActor func testCancelDeletesPartials() async throws {
        let fm = FileManager.default
        let staging = dir.appendingPathComponent("downloads")
        let models = dir.appendingPathComponent("models")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fm.createDirectory(at: models, withIntermediateDirectories: true)
        let zim = staging.appendingPathComponent("wiki.zim.new")
        let shard = models.appendingPathComponent("model.safetensors")
        let finished = models.appendingPathComponent("config.json")
        for url in [
            RangeDownloader.partialURL(for: zim), RangeDownloader.sidecarURL(for: zim),
            RangeDownloader.partialURL(for: shard), finished, zim.appendingPathExtension("journal"),
        ] {
            try Data("x".utf8).write(to: url)
        }
        let downloads = manager()
        downloads.remember(
            DownloadRecord(
                id: "w", kind: .library, catalogID: "w", label: "W", totalBytes: 10,
                files: [zim.path, shard.path, finished.path]))
        downloads.beginGroup(id: "w", label: "W", totalBytes: 10)

        await downloads.cancel("w")

        XCTAssertFalse(fm.fileExists(atPath: RangeDownloader.partialURL(for: zim).path))
        XCTAssertFalse(fm.fileExists(atPath: RangeDownloader.sidecarURL(for: zim).path))
        XCTAssertFalse(fm.fileExists(atPath: zim.appendingPathExtension("journal").path))
        XCTAssertFalse(fm.fileExists(atPath: RangeDownloader.partialURL(for: shard).path))
        // Finished files outside the staging folder are the caller's call.
        XCTAssertTrue(fm.fileExists(atPath: finished.path))
        XCTAssertNil(downloads.group("w"))
        XCTAssertTrue(DownloadRecordStore.load(dir.appendingPathComponent("active.json")).isEmpty)
    }

    @MainActor func testPausedDownloadIsRestoredAsPausedAfterRelaunch() {
        let first = manager()
        first.remember(DownloadRecord(id: "w", kind: .library, catalogID: "w", label: "Wikipedia", totalBytes: 52_700_000_000))
        first.beginGroup(id: "w", label: "Wikipedia", totalBytes: 52_700_000_000)
        first.groups[0].inFlightBytes = 12_300_000_000
        first.pause("w")

        let second = manager()
        let records = second.restore()

        XCTAssertEqual(records.map(\.userPaused), [true])
        XCTAssertEqual(second.group("w")?.state, .paused)
        XCTAssertEqual(second.group("w")?.downloadedBytes, 12_300_000_000)
        XCTAssertEqual(second.group("w")?.statusText, "Paused · 12.3 GB of 52.7 GB")
        XCTAssertEqual(second.summary?.paused, true)
        XCTAssertEqual(second.summary?.detail, "Paused · 12.3 GB of 52.7 GB")
    }

    @MainActor func testInterruptedDownloadIsNotMarkedUserPaused() {
        let first = manager()
        first.remember(DownloadRecord(id: "w", kind: .library, catalogID: "w", label: "Wikipedia", totalBytes: 100))
        first.beginGroup(id: "w", label: "Wikipedia", totalBytes: 100)
        first.saveProgress()

        XCTAssertEqual(manager().restore().map(\.userPaused), [false])
    }

    // MARK: Library files must have a checksum

    private let zim = URL(string: "https://download.kiwix.org/zim/wikipedia/wikipedia_en_test_2026-11.zim")!
    private let zimSHA = String(repeating: "ab", count: 32)

    private func meta4(sha256: String, bytes: Int = 1234) -> String {
        """
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
          <file name="wikipedia_en_test_2026-11.zim">
            <size>\(bytes)</size>
            <hash type="sha-256">\(sha256)</hash>
          </file>
        </metalink>
        """
    }

    private var opds: String {
        #"<feed><entry><link rel="http://opds-spec.org/acquisition/open-access" "#
            + #"href="https://download.kiwix.org/zim/wikipedia/wikipedia_en_test_2026-11.zim.meta4" /></entry></feed>"#
    }

    /// A download the last run started on `zim`, with or without the hash it found then.
    @MainActor private func managerRemembering(sha256: String?) -> DownloadManager {
        let downloads = manager()
        var record = DownloadRecord(id: "w", kind: .library, catalogID: "w", label: "W", totalBytes: 10)
        record.sourceURL = zim
        record.sourceBytes = 1234
        record.sourceSHA256 = sha256
        downloads.remember(record)
        return downloads
    }

    @MainActor func testRememberedSourceWithHashNeedsNoLookup() async throws {
        StubURLProtocol.reset { _ in .init(status: 500) }
        let source = try await managerRemembering(sha256: zimSHA.uppercased())
            .kiwixSource(itemID: "w", name: "wikipedia_en_test", flavour: "", fresh: false)
        XCTAssertEqual(source.url, zim)
        XCTAssertEqual(source.sha256, zimSHA)
        XCTAssertTrue(source.remembered)
        XCTAssertTrue(StubURLProtocol.seen.isEmpty)
    }

    @MainActor func testRememberedSourceWithMalformedHashFails() async throws {
        StubURLProtocol.reset { _ in .init(status: 500) }
        do {
            _ = try await managerRemembering(sha256: "abc123")
                .kiwixSource(itemID: "w", name: "wikipedia_en_test", flavour: "", fresh: false)
            XCTFail("expected a malformed hash to fail")
        } catch {
            XCTAssertEqual(error as? DownloadFailure, .noChecksum)
        }
    }

    @MainActor func testRememberedSourceWithoutHashLooksItUp() async throws {
        let xml = meta4(sha256: zimSHA)
        StubURLProtocol.reset { request in
            request.url?.lastPathComponent.hasSuffix(".meta4") == true
                ? .init(status: 200, body: Data(xml.utf8)) : .init(status: 404)
        }
        let downloads = managerRemembering(sha256: nil)
        let source = try await downloads.kiwixSource(itemID: "w", name: "wikipedia_en_test", flavour: "", fresh: false)
        XCTAssertEqual(source.url, zim)
        XCTAssertEqual(source.sha256, zimSHA)
        XCTAssertTrue(source.remembered)
        XCTAssertEqual(StubURLProtocol.seen.map(\.url), [URL(string: zim.absoluteString + ".meta4")])
        XCTAssertEqual(downloads.record("w")?.sourceSHA256, zimSHA)
    }

    @MainActor func testNoPublishedChecksumFailsTheDownload() async throws {
        let opds = opds
        StubURLProtocol.reset { request in
            request.url?.host == "opds.library.kiwix.org" ? .init(status: 200, body: Data(opds.utf8)) : .init(status: 404)
        }
        do {
            _ = try await manager().kiwixSource(itemID: "w", name: "wikipedia_en_test", flavour: "", fresh: true)
            XCTFail("expected a missing checksum to fail")
        } catch {
            XCTAssertEqual(error as? DownloadFailure, .noChecksum)
            XCTAssertEqual(DownloadManager.describe(error), "This file couldn't be checked, so it wasn't kept. Try again later.")
        }
        // Both places Kiwix publishes a hash were asked.
        XCTAssertEqual(
            StubURLProtocol.seen.compactMap(\.url?.lastPathComponent),
            ["entries", "wikipedia_en_test_2026-11.zim.meta4", "wikipedia_en_test_2026-11.zim.sha256"])
    }

    @MainActor func testMalformedPublishedChecksumFails() async throws {
        let opds = opds
        let xml = meta4(sha256: "not-a-hash")
        StubURLProtocol.reset { request in
            if request.url?.host == "opds.library.kiwix.org" { return .init(status: 200, body: Data(opds.utf8)) }
            if request.url?.lastPathComponent.hasSuffix(".meta4") == true { return .init(status: 200, body: Data(xml.utf8)) }
            return .init(status: 200, body: Data("\(String(repeating: "ab", count: 32))  wikipedia_en_test_2026-11.zim\n".utf8))
        }
        do {
            _ = try await manager().kiwixSource(itemID: "w", name: "wikipedia_en_test", flavour: "", fresh: true)
            XCTFail("expected a malformed checksum to fail")
        } catch {
            XCTAssertEqual(error as? DownloadFailure, .noChecksum)
        }
        // A malformed hash in the metalink isn't read as no hash.
        XCTAssertFalse(StubURLProtocol.seen.contains { $0.url?.lastPathComponent.hasSuffix(".sha256") == true })
    }

    @MainActor func testChecksumLookupRetriesABusyServer() async throws {
        let opds = opds
        let xml = meta4(sha256: zimSHA)
        let asked = OSAllocatedUnfairLock(initialState: 0)
        StubURLProtocol.reset { request in
            if request.url?.host == "opds.library.kiwix.org" { return .init(status: 200, body: Data(opds.utf8)) }
            let first = asked.withLock { count in
                count += 1
                return count == 1
            }
            return first ? .init(status: 503) : .init(status: 200, body: Data(xml.utf8))
        }
        let source = try await manager().kiwixSource(itemID: "w", name: "wikipedia_en_test", flavour: "", fresh: true)
        XCTAssertEqual(source.url, zim)
        XCTAssertEqual(source.sha256, zimSHA)
        XCTAssertEqual(source.bytes, 1234)
        XCTAssertEqual(asked.withLock { $0 }, 2)
    }

    @MainActor func testChecksumLookupGivesUpAfterRetries() async throws {
        let opds = opds
        StubURLProtocol.reset { request in
            request.url?.host == "opds.library.kiwix.org" ? .init(status: 200, body: Data(opds.utf8)) : .init(status: 503)
        }
        let downloads = manager()
        downloads.maxAttempts = 1
        do {
            _ = try await downloads.kiwixSource(itemID: "w", name: "wikipedia_en_test", flavour: "", fresh: true)
            XCTFail("expected the download to fail without a checksum")
        } catch {
            XCTAssertEqual(error as? DownloadFailure, .noChecksum)
        }
        XCTAssertEqual(StubURLProtocol.seen.filter { $0.url?.lastPathComponent.hasSuffix(".meta4") == true }.count, 2)
    }

    func testKiwixFeedOnlyOffersKiwixHosts() throws {
        func feed(_ hrefs: String...) -> String {
            hrefs.map { #"<link href="\#($0)" />"# }.joined(separator: "\n")
        }
        let good = "https://lb.download.kiwix.org/zim/wikipedia/wikipedia_en_all_maxi_2026-10.zim.meta4"
        XCTAssertEqual(
            try DownloadManager.kiwixFile(inOPDS: feed(good), flavour: "maxi"),
            ResolvedKiwixFile(
                file: URL(string: "https://lb.download.kiwix.org/zim/wikipedia/wikipedia_en_all_maxi_2026-10.zim")!,
                meta4: URL(string: good)))
        let bad = [
            "https://evil.example/zim/wikipedia_en_all_maxi_2026-10.zim.meta4",
            "https://download.kiwix.org.evil.example/wikipedia_en_all_maxi_2026-10.zim.meta4",
            "https://notkiwix.org/wikipedia_en_all_maxi_2026-10.zim.meta4",
            "https://download.kiwix.org/zim/wiki%2F..%2F..%2Fescape.zim.meta4",
            "https://download.kiwix.org/zim/wiki pedia.zim.meta4",
        ]
        for href in bad {
            XCTAssertNil(try DownloadManager.kiwixFile(inOPDS: feed(href), flavour: ""), href)
        }
        // A bad link doesn't hide a good one, and the flavour still picks among the good ones.
        let nopic = "https://download.kiwix.org/zim/wikipedia/wikipedia_en_all_nopic_2026-10.zim.meta4"
        XCTAssertEqual(try DownloadManager.kiwixFile(inOPDS: feed(bad[0], nopic, good), flavour: "maxi")?.meta4, URL(string: good))
        XCTAssertEqual(try DownloadManager.kiwixFile(inOPDS: feed(bad[0], nopic), flavour: "maxi")?.meta4, URL(string: nopic))
    }

    func testKiwixURLPolicy() {
        XCTAssertTrue(KiwixURLPolicy.isAllowedSource(URL(string: "https://kiwix.org/a.zim")!))
        XCTAssertTrue(KiwixURLPolicy.isAllowedSource(URL(string: "https://lb.download.kiwix.org/a.zim.meta4")!))
        XCTAssertTrue(KiwixURLPolicy.isAllowedSource(URL(string: "HTTPS://Download.Kiwix.ORG/a.zim")!))
        XCTAssertFalse(KiwixURLPolicy.isAllowedSource(URL(string: "http://download.kiwix.org/a.zim")!))
        XCTAssertFalse(KiwixURLPolicy.isAllowedSource(URL(string: "https://evilkiwix.org/a.zim")!))
        XCTAssertFalse(KiwixURLPolicy.isAllowedSource(URL(string: "https://kiwix.org.evil.example/a.zim")!))
        XCTAssertFalse(KiwixURLPolicy.isAllowedSource(URL(string: "file:///tmp/a.zim")!))

        XCTAssertTrue(KiwixURLPolicy.isAllowedFileName("wikipedia_en_100_full_2026-11.zim"))
        XCTAssertFalse(KiwixURLPolicy.isAllowedFileName(".zim"))
        XCTAssertFalse(KiwixURLPolicy.isAllowedFileName("wikipedia.zim.meta4"))
        XCTAssertFalse(KiwixURLPolicy.isAllowedFileName("wikipedia.zim\n"))
        XCTAssertFalse(KiwixURLPolicy.isAllowedFileName("../wikipedia.zim"))
        XCTAssertFalse(KiwixURLPolicy.isAllowedFileName("wiki/pedia.zim"))
        XCTAssertFalse(KiwixURLPolicy.isAllowedFileName("wiki pedia.zim"))
        XCTAssertFalse(KiwixURLPolicy.isAllowedFileName("wikipédia.zim"))
        XCTAssertFalse(KiwixURLPolicy.isAllowedFile(URL(string: "https://download.kiwix.org/zim/%2E%2E%2Fescape.zim")!))
    }

    func testTransientErrors() {
        XCTAssertTrue(DownloadManager.isTransient(URLError(.notConnectedToInternet)))
        XCTAssertTrue(DownloadManager.isTransient(URLError(.networkConnectionLost)))
        XCTAssertTrue(DownloadManager.isTransient(DownloadFailure.http(503)))
        XCTAssertFalse(DownloadManager.isTransient(DownloadFailure.http(404)))
        XCTAssertFalse(DownloadManager.isTransient(DownloadFailure.damaged))
        XCTAssertFalse(DownloadManager.isTransient(DownloadFailure.noChecksum))
        XCTAssertTrue(DownloadManager.isCancellation(CancellationError()))
    }
}

final class FileHasherTests: XCTestCase {
    func testKnownVector() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        let hash = try await FileHasher.sha256(of: file)
        XCTAssertEqual(hash, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let matches = try await FileHasher.verify(file, sha256: hash.uppercased())
        XCTAssertTrue(matches)
        let mismatch = try await FileHasher.verify(file, sha256: String(repeating: "0", count: 64))
        XCTAssertFalse(mismatch)
    }

    func testStreamsFilesLargerThanOneChunk() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let pattern = Data((0..<251).map { UInt8($0) })
        var data = Data()
        while data.count < FileHasher.chunkSize * 2 + 12_345 { data.append(pattern) }
        try data.write(to: file)
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let hash = try await FileHasher.sha256(of: file)
        XCTAssertEqual(hash, expected)
    }

    func testKiwixMeta4() {
        let xml = """
            <metalink xmlns="urn:ietf:params:xml:ns:metalink">
              <file name="wikipedia_en_100_full_2026-11.zim">
                <size>364603062</size>
                <hash type="md5">0519711853017566c3e2b88778eb093d</hash>
                <hash type="sha-1">47a19708ead7480996211641e859c16dcfe31810</hash>
                <hash type="sha-256">33B2B1DA5A5D6C1B082A2EF91D303361F9951C3B31183F99A4D55AFE33EDEE07</hash>
                <pieces length="4194304" type="sha-1"><hash>ce7f360dfdbe943c85b012264888d8e9c25e5367</hash></pieces>
              </file>
            </metalink>
            """
        let info = KiwixChecksum.parseMeta4(xml)
        XCTAssertEqual(info.bytes, 364_603_062)
        XCTAssertEqual(info.sha256, "33b2b1da5a5d6c1b082a2ef91d303361f9951c3b31183f99a4d55afe33edee07")
        XCTAssertEqual(KiwixChecksum.parseMeta4("<metalink/>"), KiwixChecksum.Info())
        // A malformed hash is kept as found, so the check fails instead of reading it as no hash.
        XCTAssertEqual(KiwixChecksum.parseMeta4(#"<hash type="sha-256">abc</hash>"#).sha256, "abc")
    }

    func testSHA256Validation() {
        let hash = "33b2b1da5a5d6c1b082a2ef91d303361f9951c3b31183f99a4d55afe33edee07"
        XCTAssertEqual(KiwixChecksum.validSHA256(hash), hash)
        XCTAssertEqual(KiwixChecksum.validSHA256(hash.uppercased()), hash)
        XCTAssertNil(KiwixChecksum.validSHA256(nil))
        XCTAssertNil(KiwixChecksum.validSHA256(""))
        XCTAssertNil(KiwixChecksum.validSHA256(String(hash.dropLast())))
        XCTAssertNil(KiwixChecksum.validSHA256(hash + "0"))
        XCTAssertNil(KiwixChecksum.validSHA256(String(hash.dropLast()) + "g"))
        XCTAssertNil(KiwixChecksum.validSHA256(String(hash.dropLast()) + "\n"))
        // Fullwidth digits count as hex digits to Character, not here.
        XCTAssertNil(KiwixChecksum.validSHA256(String(hash.dropLast()) + "\u{FF10}"))
    }

    func testKiwixSHA256File() {
        XCTAssertEqual(
            KiwixChecksum.parseSHA256File(
                "33b2b1da5a5d6c1b082a2ef91d303361f9951c3b31183f99a4d55afe33edee07  wikipedia_en_100_full_2026-11.zim\n"),
            "33b2b1da5a5d6c1b082a2ef91d303361f9951c3b31183f99a4d55afe33edee07")
        XCTAssertNil(KiwixChecksum.parseSHA256File("<html>Not Found</html>"))
        XCTAssertNil(KiwixChecksum.parseSHA256File(""))
    }
}
