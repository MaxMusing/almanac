import Foundation

/// Why a download stopped, in terms `DownloadManager.describe` turns into plain words.
enum DownloadFailure: Error, Equatable {
    /// The finished file didn't match its SHA-256, or came out the wrong size.
    case damaged
    /// The server's copy changed while it was downloading and starting over didn't help.
    case sourceChanged
    /// The server answered with this HTTP status.
    case http(Int)
    /// Kiwix publishes no valid SHA-256 for a Library file, so it can't be checked.
    case noChecksum
}

/// What `RangeDownloader` keeps next to a partial file (`<dest>.partial.json`), so a download can
/// continue after a pause, a quit, a crash or a restart.
struct PartialDownloadInfo: Codable, Equatable, Sendable {
    var url: URL
    /// Exact size of the finished file, when it is pinned (catalog, Kiwix metalink).
    var expectedBytes: Int64?
    var sha256: String?
    var etag: String?
    var lastModified: String?
    /// Full size the server reported for the file.
    var totalBytes: Int64?

    /// Whether a partial file made for `other` can be continued for this download.
    func matches(_ other: PartialDownloadInfo) -> Bool {
        url == other.url && expectedBytes == other.expectedBytes && sha256?.lowercased() == other.sha256?.lowercased()
    }

    /// Whether a partial file made for `other`'s file without a hash (by an older version) can carry
    /// on under `other`'s hash. The check at the end covers what is already there.
    func canTakeHash(of other: PartialDownloadInfo) -> Bool {
        url == other.url && sha256 == nil && other.sha256 != nil
    }
}

/// Downloads one file over HTTP into `<dest>.partial`, appending with `Range: bytes=N-` when part of
/// it is already there.
///
/// Hugging Face and Kiwix both redirect (to a CDN, to a mirror), and mirrors may disagree on
/// ETags, so when the file has a SHA-256 the partial is trusted on its size and the
/// `Content-Range` total, and the hash check at the end catches anything else. Without a hash,
/// `If-Range` with the saved ETag or Last-Modified date makes a changed file come back whole
/// (200), which restarts it from zero.
final class RangeDownloader: Sendable {
    static let shared = RangeDownloader()

    let session: URLSession
    private let router: TransferRouter

    init(configuration: URLSessionConfiguration = .default) {
        let config = configuration
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        let router = TransferRouter()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "Almanac downloads"
        self.router = router
        session = URLSession(configuration: config, delegate: router, delegateQueue: queue)
    }

    static func partialURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(destination.lastPathComponent + ".partial")
    }

    static func sidecarURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(destination.lastPathComponent + ".partial.json")
    }

    /// Deletes the partial file and its sidecar.
    static func removePartial(for destination: URL) {
        try? FileManager.default.removeItem(at: partialURL(for: destination))
        try? FileManager.default.removeItem(at: sidecarURL(for: destination))
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Fetches `url` into `partialURL(for: destination)` and returns that file once it is whole.
    /// The caller verifies it and moves it into place. `progress` gets the bytes in the partial
    /// file so far, starting with what was already there.
    func fetch(
        _ url: URL, to destination: URL, exactBytes: Int64?, sha256: String?,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let partial = Self.partialURL(for: destination)
        let sidecar = Self.sidecarURL(for: destination)
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let wanted = PartialDownloadInfo(url: url, expectedBytes: exactBytes, sha256: sha256)
        var info = wanted
        let saved = fm.fileExists(atPath: partial.path) ? Self.readSidecar(sidecar) : nil
        if let saved, saved.matches(wanted) {
            info = saved
        } else if let saved, saved.canTakeHash(of: wanted) {
            info.totalBytes = saved.totalBytes
        } else {
            try? fm.removeItem(at: partial)
        }
        if !fm.fileExists(atPath: partial.path) { fm.createFile(atPath: partial.path, contents: nil) }
        try Self.writeSidecar(info, to: sidecar)

        // A changed file restarts from zero once; a second change in one go is a real failure.
        for _ in 0..<3 {
            try Task.checkCancellation()
            var offset = Self.fileSize(partial)
            if let exactBytes, offset > exactBytes {
                try Self.truncate(partial)
                offset = 0
            }
            progress(offset)
            if offset > 0, let whole = exactBytes ?? info.totalBytes, offset == whole { return partial }

            let request = Self.request(for: url, offset: offset, info: info)
            let transfer = RangeTransfer(
                partial: partial, offset: offset, exactBytes: exactBytes, knownTotal: info.totalBytes,
                progress: progress
            ) { [info] etag, lastModified, total in
                var updated = info
                updated.etag = etag
                updated.lastModified = lastModified
                updated.totalBytes = total
                try? Self.writeSidecar(updated, to: sidecar)
            }
            let outcome = try await run(transfer, request: request)
            info = Self.readSidecar(sidecar) ?? info
            switch outcome {
            case .finished, .alreadyComplete:
                let size = Self.fileSize(partial)
                if let exactBytes, size != exactBytes {
                    // Short means the connection dropped; the retry continues from here.
                    if size < exactBytes { throw URLError(.networkConnectionLost) }
                    Self.removePartial(for: destination)
                    throw DownloadFailure.damaged
                }
                return partial
            case .restartFresh:
                try Self.truncate(partial)
                info = wanted
                try Self.writeSidecar(info, to: sidecar)
            }
        }
        throw DownloadFailure.sourceChanged
    }

    private func run(_ transfer: RangeTransfer, request: URLRequest) async throws -> RangeTransfer.Outcome {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RangeTransfer.Outcome, Error>) in
                let task = session.dataTask(with: request)
                router.add(transfer, for: task.taskIdentifier)
                transfer.start(task, continuation: cont)
            }
        } onCancel: {
            transfer.cancel()
        }
    }

    // MARK: Pieces kept pure for tests

    /// The GET for the bytes after `offset`.
    static func request(for url: URL, offset: Int64, info: PartialDownloadInfo) -> URLRequest {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Bytes as stored, so sizes and hashes are those of the file itself.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        guard offset > 0 else { return request }
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        if info.sha256 == nil {
            if let etag = info.etag, !etag.hasPrefix("W/") {
                request.setValue(etag, forHTTPHeaderField: "If-Range")
            } else if let lastModified = info.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Range")
            }
        }
        return request
    }

    enum ResponseAction: Equatable {
        /// 206 from `offset`: append to the partial file.
        case append
        /// 200: the server sent the whole file (it ignored Range, or If-Range saw a change). Write it from zero.
        case restart
        /// Drop the partial file and ask again without a range.
        case restartFresh
        /// 416 with every byte already here.
        case alreadyComplete
        case fail(Int)
    }

    static func action(
        status: Int, contentRange: String?, offset: Int64, exactBytes: Int64?, knownTotal: Int64?
    ) -> ResponseAction {
        switch status {
        case 206:
            guard let range = parseContentRange(contentRange), range.start == offset else { return .restartFresh }
            if let total = range.total {
                if let exactBytes, total != exactBytes { return .restartFresh }
                if let knownTotal, total != knownTotal { return .restartFresh }
            }
            return .append
        case 200:
            return .restart
        case 416:
            if let whole = exactBytes ?? knownTotal, offset == whole { return .alreadyComplete }
            return .restartFresh
        default:
            return .fail(status)
        }
    }

    /// `bytes 100-199/1000` → (100, 1000); the total is nil for `*`.
    static func parseContentRange(_ header: String?) -> (start: Int64, total: Int64?)? {
        guard let header = header?.trimmingCharacters(in: .whitespaces).lowercased(), header.hasPrefix("bytes ") else {
            return nil
        }
        let spec = header.dropFirst("bytes ".count)
        let parts = spec.split(separator: "/", maxSplits: 1)
        guard parts.count == 2, let dash = parts[0].firstIndex(of: "-"), let start = Int64(parts[0][..<dash]) else {
            return nil
        }
        return (start, Int64(parts[1]))
    }

    // MARK: Files

    static func readSidecar(_ url: URL) -> PartialDownloadInfo? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PartialDownloadInfo.self, from: data)
    }

    static func writeSidecar(_ info: PartialDownloadInfo, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(info).write(to: url, options: .atomic)
    }

    private static func truncate(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
    }
}

/// Hands each task's delegate calls to its `RangeTransfer`, and keeps the Range header across redirects.
final class TransferRouter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var transfers: [Int: RangeTransfer] = [:]

    func add(_ transfer: RangeTransfer, for id: Int) {
        lock.withLock { transfers[id] = transfer }
    }

    private func transfer(_ id: Int, remove: Bool = false) -> RangeTransfer? {
        lock.withLock { remove ? transfers.removeValue(forKey: id) : transfers[id] }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        var next = request
        for field in ["Range", "If-Range", "Accept-Encoding"] {
            if let value = task.originalRequest?.value(forHTTPHeaderField: field) {
                next.setValue(value, forHTTPHeaderField: field)
            }
        }
        completionHandler(next)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(transfer(dataTask.taskIdentifier)?.receive(response) ?? .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        transfer(dataTask.taskIdentifier)?.receive(data, task: dataTask)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        transfer(task.taskIdentifier, remove: true)?.complete(error)
    }
}

/// One HTTP request appending to a partial file. Its delegate calls arrive one at a time on the
/// session's serial queue; `lock` guards what `start` and `cancel` touch from other threads.
final class RangeTransfer: @unchecked Sendable {
    enum Outcome { case finished, restartFresh, alreadyComplete }

    let partial: URL
    let offset: Int64
    let exactBytes: Int64?
    let knownTotal: Int64?
    let progress: @Sendable (Int64) -> Void
    let saveValidators: @Sendable (_ etag: String?, _ lastModified: String?, _ total: Int64?) -> Void

    private var handle: FileHandle?
    private var written: Int64 = 0
    private var expectedEnd: Int64?
    private var outcome: Outcome = .finished
    private var failure: Error?
    private var lastReport: UInt64 = 0

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Outcome, Error>?
    private var task: URLSessionDataTask?
    private var cancelled = false

    init(
        partial: URL, offset: Int64, exactBytes: Int64?, knownTotal: Int64?,
        progress: @escaping @Sendable (Int64) -> Void,
        saveValidators: @escaping @Sendable (String?, String?, Int64?) -> Void
    ) {
        self.partial = partial
        self.offset = offset
        self.exactBytes = exactBytes
        self.knownTotal = knownTotal
        self.progress = progress
        self.saveValidators = saveValidators
    }

    func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Outcome, Error>) {
        let alreadyCancelled = lock.withLock {
            self.task = task
            self.continuation = continuation
            return cancelled
        }
        if alreadyCancelled { task.cancel() }
        task.resume()
    }

    func cancel() {
        let task = lock.withLock {
            cancelled = true
            return self.task
        }
        task?.cancel()
    }

    func receive(_ response: URLResponse) -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else {
            failure = URLError(.badServerResponse)
            return .cancel
        }
        let contentRange = http.value(forHTTPHeaderField: "Content-Range")
        let action = RangeDownloader.action(
            status: http.statusCode, contentRange: contentRange, offset: offset, exactBytes: exactBytes,
            knownTotal: knownTotal)
        switch action {
        case .append, .restart:
            let length = http.expectedContentLength
            var total: Int64?
            if action == .append {
                total = RangeDownloader.parseContentRange(contentRange)?.total
            } else if length >= 0 {
                total = length
            }
            if action == .restart, let exactBytes, let total, total != exactBytes {
                failure = DownloadFailure.sourceChanged
                return .cancel
            }
            do {
                let handle = try FileHandle(forWritingTo: partial)
                let start: Int64 = action == .append ? offset : 0
                try handle.truncate(atOffset: UInt64(start))
                try handle.seek(toOffset: UInt64(start))
                self.handle = handle
                written = start
            } catch {
                failure = error
                return .cancel
            }
            expectedEnd = length >= 0 ? written + length : nil
            saveValidators(
                http.value(forHTTPHeaderField: "ETag"), http.value(forHTTPHeaderField: "Last-Modified"), total)
            progress(written)
            return .allow
        case .restartFresh:
            outcome = .restartFresh
            return .cancel
        case .alreadyComplete:
            outcome = .alreadyComplete
            return .cancel
        case .fail(let status):
            failure = DownloadFailure.http(status)
            return .cancel
        }
    }

    func receive(_ data: Data, task: URLSessionDataTask) {
        guard let handle, failure == nil else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            failure = error
            task.cancel()
            return
        }
        written += Int64(data.count)
        let now = DispatchTime.now().uptimeNanoseconds
        if now - lastReport > 200_000_000 {
            lastReport = now
            progress(written)
        }
    }

    func complete(_ error: Error?) {
        if let handle {
            try? handle.synchronize()
            try? handle.close()
            self.handle = nil
        }
        let (cont, wasCancelled) = lock.withLock {
            let cont = continuation
            continuation = nil
            return (cont, cancelled)
        }
        guard let cont else { return }
        // Everything received is on disk now, also when the connection dropped: report it, so
        // what the next attempt resumes from matches what was shown.
        if handle != nil || written > 0 { progress(written) }
        if wasCancelled {
            cont.resume(throwing: CancellationError())
        } else if let failure {
            cont.resume(throwing: failure)
        } else if outcome != .finished {
            cont.resume(returning: outcome)
        } else if let error {
            cont.resume(throwing: error)
        } else if let expectedEnd, written < expectedEnd {
            cont.resume(throwing: URLError(.networkConnectionLost))
        } else {
            cont.resume(returning: .finished)
        }
    }
}
