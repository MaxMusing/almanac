import CryptoKit
import Foundation

/// SHA-256 of a file, read in chunks off the main thread, so a 50 GB Library file never sits in memory.
enum FileHasher {
    static let chunkSize = 8 << 20

    /// Hex SHA-256 of `url`. `progress` gets the fraction read so far. Stops when the task is cancelled.
    static func sha256(of url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> String {
        let work = Task.detached(priority: .utility) { try hash(url, progress: progress) }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Whether `url` hashes to `expected` (hex, any case).
    static func verify(_ url: URL, sha256 expected: String, progress: (@Sendable (Double) -> Void)? = nil) async throws
        -> Bool
    {
        try await sha256(of: url, progress: progress) == expected.lowercased()
    }

    private static func hash(_ url: URL, progress: (@Sendable (Double) -> Void)?) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let total = max(1, RangeDownloader.fileSize(url))
        var hasher = SHA256()
        var read: Int64 = 0
        var reported: Int64 = 0
        while true {
            try Task.checkCancellation()
            let chunk: Data? = try autoreleasepool { try handle.read(upToCount: chunkSize) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            read += Int64(chunk.count)
            if read - reported >= 128 << 20 {
                reported = read
                progress?(min(1, Double(read) / Double(total)))
            }
        }
        progress?(1)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Size and SHA-256 Kiwix publishes for each Library file: in the `.meta4` metalink next to the
/// file, and in `<file>.sha256`.
enum KiwixChecksum {
    struct Info: Equatable, Sendable {
        var bytes: Int64?
        var sha256: String?
    }

    /// The `<size>` and `<hash type="sha-256">` of a metalink.
    static func parseMeta4(_ xml: String) -> Info {
        var info = Info()
        if let size = firstMatch(#"<size>\s*(\d+)\s*</size>"#, in: xml) { info.bytes = Int64(size) }
        if let hash = firstMatch(#"<hash\s+type="sha-256"\s*>\s*([0-9a-fA-F]{64})\s*</hash>"#, in: xml) {
            info.sha256 = hash.lowercased()
        }
        return info
    }

    /// The hash in a `sha256sum`-style line: `<64 hex>  <file name>`.
    static func parseSHA256File(_ text: String) -> String? {
        guard let first = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0.isNewline }).first,
            first.count == 64, first.allSatisfy(\.isHexDigit)
        else { return nil }
        return first.lowercased()
    }

    /// Fetches the size and hash for `file`, from its metalink and else from `<file>.sha256`.
    /// Returns what it found; an empty `Info` when neither answers.
    static func fetch(for file: URL, meta4: URL?, session: URLSession = .shared) async -> Info {
        var info = Info()
        if let meta4, let text = await text(at: meta4, session: session) {
            info = parseMeta4(text)
        }
        if info.sha256 == nil, let text = await text(at: URL(string: file.absoluteString + ".sha256")!, session: session) {
            info.sha256 = parseSHA256File(text)
        }
        return info
    }

    private static func text(at url: URL, session: URLSession) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        guard let result = try? await session.data(for: request),
            (result.1 as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return String(data: result.0, encoding: .utf8)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
            let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(m.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }
}
