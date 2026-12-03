import XCTest

@testable import Almanac

/// The copy both directions of a drive use: hashed while copying, renamed only when right,
/// resumable from a partial file it can prove, cancellable.
final class VerifiedCopyTests: XCTestCase {
    private var dir: URL!
    private var source: URL!
    private var destination: URL!
    private let data = Data((0..<10_240).map { UInt8(($0 * 13) % 256) })

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-copy-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        source = dir.appendingPathComponent("source.bin")
        destination = dir.appendingPathComponent("out/copy.bin")
        try data.write(to: source)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var partial: URL { VerifiedCopy.partialURL(for: destination) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testCopiesAndHashes() async throws {
        let result = try await VerifiedCopy.copy(
            from: source, to: destination, expectedBytes: Int64(data.count), sha256: [DriveFixture.sha(data)], chunkSize: 1_000)
        XCTAssertEqual(result, VerifiedCopy.Result(bytes: Int64(data.count), sha256: DriveFixture.sha(data), resumedFrom: 0))
        XCTAssertEqual(try Data(contentsOf: destination), data)
        XCTAssertFalse(exists(partial))
    }

    func testAMismatchIsNeverRenamedIntoPlace() async throws {
        do {
            _ = try await VerifiedCopy.copy(from: source, to: destination, sha256: [String(repeating: "1", count: 64)])
            XCTFail("copied a file that doesn't match")
        } catch {
            XCTAssertEqual(error as? VerifiedCopy.Failure, .damaged)
        }
        XCTAssertFalse(exists(destination))
        XCTAssertFalse(exists(partial))
    }

    func testEveryHashMustMatch() async throws {
        // The manifest agrees, the catalog's pin doesn't: refused.
        do {
            _ = try await VerifiedCopy.copy(from: source, to: destination, sha256: [DriveFixture.sha(data), String(repeating: "2", count: 64)])
            XCTFail("copied a file that doesn't match its pin")
        } catch {
            XCTAssertEqual(error as? VerifiedCopy.Failure, .damaged)
        }
        XCTAssertFalse(exists(destination))
    }

    func testWrongSizeAndLinksAreRefused() async throws {
        do {
            _ = try await VerifiedCopy.copy(from: source, to: destination, expectedBytes: 5)
            XCTFail("copied a file of the wrong size")
        } catch {
            XCTAssertEqual(error as? VerifiedCopy.Failure, .sizeMismatch)
        }
        let link = dir.appendingPathComponent("link.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        do {
            _ = try await VerifiedCopy.copy(from: link, to: destination)
            XCTFail("followed a symbolic link")
        } catch {
            XCTAssertEqual(error as? VerifiedCopy.Failure, .symbolicLink)
        }
        XCTAssertFalse(exists(destination))
    }

    func testResumesFromAPartialItCanProve() async throws {
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.prefix(4_000).write(to: partial)
        let checked = Box<Bool>(false)
        let result = try await VerifiedCopy.copy(from: source, to: destination, sha256: [DriveFixture.sha(data)], chunkSize: 1_000) { step in
            if case .checking = step { checked.value = true }
        }
        XCTAssertEqual(result.resumedFrom, 4_000)
        XCTAssertEqual(result.sha256, DriveFixture.sha(data))
        XCTAssertEqual(try Data(contentsOf: destination), data)
        XCTAssertTrue(checked.value)
    }

    func testStartsAgainWhenThePartialDoesNotMatch() async throws {
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        var damaged = data.prefix(4_000)
        damaged[damaged.startIndex + 100] ^= 0xFF
        try damaged.write(to: partial)
        let result = try await VerifiedCopy.copy(from: source, to: destination, sha256: [DriveFixture.sha(data)], chunkSize: 1_000)
        XCTAssertEqual(result.resumedFrom, 0)
        XCTAssertEqual(try Data(contentsOf: destination), data)

        // Longer than the source: also from the start.
        try (data + Data([1, 2, 3])).write(to: partial)
        try FileManager.default.removeItem(at: destination)
        let again = try await VerifiedCopy.copy(from: source, to: destination, sha256: [DriveFixture.sha(data)])
        XCTAssertEqual(again.resumedFrom, 0)
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testCancellingKeepsAResumablePartial() async throws {
        let source = source!
        let destination = destination!
        let outcome = Box<Error?>(nil)
        let task = Task {
            do {
                _ = try await VerifiedCopy.copy(from: source, to: destination, chunkSize: 1_024) { step in
                    // Cancels the copy itself after three chunks.
                    if case .copied(let bytes) = step, bytes >= 3_072 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            } catch {
                outcome.value = error
            }
        }
        await task.value
        XCTAssertTrue(outcome.value is CancellationError)
        XCTAssertFalse(exists(destination))
        let kept = try Data(contentsOf: partial)
        XCTAssertEqual(kept.count, 3_072)
        XCTAssertEqual(kept, data.prefix(3_072))

        let result = try await VerifiedCopy.copy(from: source, to: destination, sha256: [DriveFixture.sha(data)], chunkSize: 1_024)
        XCTAssertEqual(result.resumedFrom, 3_072)
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testReplacesAnOlderFileAtTheDestination() async throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: destination)
        _ = try await VerifiedCopy.copy(from: source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testDescribesFailuresPlainly() {
        XCTAssertTrue(DriveError.describe(POSIXError(.EIO), side: .toDrive).contains("disconnected"))
        XCTAssertTrue(DriveError.describe(POSIXError(.ENOSPC), side: .toDrive).contains("drive is full"))
        XCTAssertTrue(DriveError.describe(POSIXError(.ENOSPC), side: .fromDrive).contains("This Mac is out of space"))
        XCTAssertTrue(DriveError.describe(VerifiedCopy.Failure.damaged, side: .fromDrive).contains("damaged"))
        XCTAssertTrue(DriveError.describe(DriveManifestError.newerSchema, side: .fromDrive).contains("newer version"))
    }
}

/// A value a `@Sendable` callback can set.
final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
