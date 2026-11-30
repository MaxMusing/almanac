import CryptoKit
import Foundation

/// One user-visible download (a whole model, or one Library item), made of one or more files.
struct DownloadGroup: Identifiable, Hashable, Sendable {
    enum State: String, Sendable { case running, verifying, done, failed }
    var id: String
    var label: String
    var totalBytes: Int64
    var completedBytes: Int64 = 0
    var inFlightBytes: Int64 = 0
    var state: State = .running
    var error: String?

    var downloadedBytes: Int64 { completedBytes + inFlightBytes }
    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }
}

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published var items: [DownloadProgress] = []
    @Published var groups: [DownloadGroup] = []
    /// "About 12 min left" for everything downloading, smoothed and rate-limited by `DownloadETA`.
    @Published var timeLeft: String?

    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var destinations: [Int: (id: String, group: String, dest: URL, sha256: String?)] = [:]
    private var resumeData: [String: Data] = [:]
    private var continuationHandlers: [String: CheckedContinuation<URL, Error>] = [:]
    private var eta = DownloadETA()
    private var etaGroupIDs: [String] = []

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 24
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    struct Summary: Equatable {
        var title: String
        var detail: String
        var fraction: Double
        var failed: Bool
    }

    /// What the sidebar shows: active downloads combined, or the first failure.
    var summary: Summary? {
        let active = groups.filter { $0.state == .running || $0.state == .verifying }
        if let failed = groups.first(where: { $0.state == .failed }), active.isEmpty {
            return Summary(
                title: "Download stopped", detail: "\(failed.label) · \(failed.error ?? "Check your connection.")",
                fraction: failed.fraction, failed: true)
        }
        guard !active.isEmpty else { return nil }
        let total = active.reduce(Int64(0)) { $0 + $1.totalBytes }
        let done = active.reduce(Int64(0)) { $0 + $1.downloadedBytes }
        let title = active.count == 1 ? "Downloading \(active[0].label)" : "Downloading \(active.count) items"
        var detail = Format.progress(done, of: total)
        if active.allSatisfy({ $0.state == .verifying }) {
            detail = "Verifying…"
        } else if let timeLeft, total > done {
            detail += " · " + timeLeft
        }
        return Summary(
            title: title, detail: detail, fraction: total > 0 ? Double(done) / Double(total) : 0,
            failed: false)
    }

    func group(_ id: String) -> DownloadGroup? { groups.first { $0.id == id } }

    /// Feeds the combined progress of running downloads to the time-left estimate.
    func refreshTimeLeft(now: Date = Date()) {
        let running = groups.filter { $0.state == .running }
        let ids = running.map(\.id)
        if ids.isEmpty {
            eta = DownloadETA()
            etaGroupIDs = []
            if timeLeft != nil { timeLeft = nil }
            return
        }
        if ids != etaGroupIDs {
            // Bytes from a download that just joined or left would read as a burst of speed.
            eta.restartSampling()
            etaGroupIDs = ids
        }
        eta.sample(
            downloaded: running.reduce(0) { $0 + $1.downloadedBytes },
            total: running.reduce(0) { $0 + $1.totalBytes }, at: now)
        if timeLeft != eta.label { timeLeft = eta.label }
    }

    func beginGroup(id: String, label: String, totalBytes: Int64) {
        updateGroup(id) { g in
            g.label = label
            g.totalBytes = totalBytes
            g.state = .running
            g.error = nil
        } create: {
            DownloadGroup(id: id, label: label, totalBytes: totalBytes)
        }
    }

    func finishGroup(id: String, error: Error?) {
        updateGroup(id) { g in
            if let error {
                g.state = .failed
                g.error = Self.describe(error)
            } else {
                g.state = .done
                g.completedBytes = g.totalBytes
                g.inFlightBytes = 0
            }
        }
        if error == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.groups.removeAll { $0.id == id && $0.state == .done }
            }
        }
    }

    func dismissFailed() {
        groups.removeAll { $0.state == .failed }
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "You're offline. It resumes when you retry."
            case NSURLErrorTimedOut: return "The server stopped responding."
            case NSURLErrorCannotDecodeContentData: return "The file didn't match its checksum."
            default: break
            }
        }
        return ns.localizedDescription
    }

    private func updateGroup(_ id: String, _ change: (inout DownloadGroup) -> Void, create: (() -> DownloadGroup)? = nil) {
        if let i = groups.firstIndex(where: { $0.id == id }) {
            change(&groups[i])
        } else if var g = create?() {
            change(&g)
            groups.append(g)
        }
    }

    func download(
        id: String,
        label: String,
        group: String? = nil,
        from url: URL,
        to destination: URL,
        expectedBytes: Int64?,
        sha256: String?
    ) async throws -> URL {
        let groupID = group ?? id
        if FileManager.default.fileExists(atPath: destination.path) {
            updateGroup(groupID) { $0.completedBytes += expectedBytes ?? 0 }
            return destination
        }
        try? FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        update(
            DownloadProgress(
                id: id, label: label, fraction: 0, bytesDownloaded: 0,
                bytesTotal: expectedBytes ?? 0, state: .running))

        let url = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            continuationHandlers[id] = cont
            let task: URLSessionDownloadTask
            if let data = resumeData[id] {
                task = session.downloadTask(withResumeData: data)
                resumeData[id] = nil
            } else {
                task = session.downloadTask(with: url)
            }
            tasks[id] = task
            destinations[task.taskIdentifier] = (id, groupID, destination, sha256)
            task.resume()
        }
        updateGroup(groupID) { g in
            g.completedBytes += expectedBytes ?? 0
            g.inFlightBytes = 0
        }
        return url
    }

    func downloadHuggingFaceModel(_ model: CatalogModel) async throws -> URL {
        let destRoot = AppPaths.models.appendingPathComponent(
            "\(model.id)@\(model.hf.revision.prefix(12))", isDirectory: true)
        try FileManager.default.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let ready = destRoot.appendingPathComponent(".ready")
        // Only what's missing: a fresh install gets everything, an incomplete one just the rest.
        let missing = model.missingFiles(in: destRoot)
        if missing.isEmpty {
            if !FileManager.default.fileExists(atPath: ready.path) { try Data().write(to: ready) }
            return destRoot
        }
        for file in missing {
            try? FileManager.default.removeItem(at: destRoot.appendingPathComponent(file.path))
        }
        beginGroup(id: model.id, label: model.name, totalBytes: missing.reduce(0) { $0 + ($1.bytes ?? 0) })
        do {
            for file in missing {
                let url = URL(
                    string:
                        "https://huggingface.co/\(model.hf.repo)/resolve/\(model.hf.revision)/\(file.path)?download=true"
                )!
                let dest = destRoot.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(
                    at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try await download(
                    id: "\(model.id):\(file.path)",
                    label: model.name,
                    group: model.id,
                    from: url,
                    to: dest,
                    expectedBytes: file.bytes,
                    sha256: file.sha256
                )
            }
            guard model.missingFiles(in: destRoot).isEmpty else { throw URLError(.cannotDecodeContentData) }
            try Data().write(to: ready)
            finishGroup(id: model.id, error: nil)
            return destRoot
        } catch {
            finishGroup(id: model.id, error: error)
            throw error
        }
    }

    /// Library file already on disk for a Kiwix name (any edition), if any.
    static func existingZim(named name: String, flavour: String) -> URL? {
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: AppPaths.library, includingPropertiesForKeys: nil)) ?? []
        let prefix = flavour.isEmpty ? "\(name)_" : "\(name)_\(flavour)_"
        return files.filter { $0.pathExtension == "zim" && $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .first
    }

    func downloadKiwix(name: String, flavour: String, label: String, bytes: Int64, itemID: String)
        async throws -> URL
    {
        if let existing = Self.existingZim(named: name, flavour: flavour) {
            return existing
        }
        beginGroup(id: itemID, label: label, totalBytes: bytes)
        do {
            let zimURL = try await resolveKiwixURL(name: name, flavour: flavour)
            let filename = zimURL.lastPathComponent
            let finalURL = AppPaths.library.appendingPathComponent(filename)
            let staging = AppPaths.downloads.appendingPathComponent(filename + ".new")
            let downloaded = try await download(
                id: itemID, label: label, group: itemID, from: zimURL, to: staging,
                expectedBytes: bytes, sha256: nil)
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try FileManager.default.removeItem(at: finalURL)
            }
            try FileManager.default.moveItem(at: downloaded, to: finalURL)
            finishGroup(id: itemID, error: nil)
            return finalURL
        } catch {
            finishGroup(id: itemID, error: error)
            throw error
        }
    }

    private func resolveKiwixURL(name: String, flavour: String) async throws -> URL {
        let query = "https://opds.library.kiwix.org/catalog/v2/entries?count=5&name=\(name)"
        let (data, _) = try await URLSession.shared.data(from: URL(string: query)!)
        let xml = String(data: data, encoding: .utf8) ?? ""
        let pattern = #"href="(https://[^"]+\.zim\.meta4)""#
        let re = try NSRegularExpression(pattern: pattern)
        let hrefs = re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap {
            Range($0.range(at: 1), in: xml).map { String(xml[$0]) }
        }
        let meta4 =
            hrefs.first {
                flavour.isEmpty || $0.contains("_\(flavour)_") || $0.contains("_\(flavour).")
            } ?? hrefs.first
        guard let meta4 else {
            if name == "wikipedia_en_100" {
                return URL(string: "https://download.kiwix.org/zim/wikipedia/wikipedia_en_100_full_2026-11.zim")!
            }
            throw URLError(.badURL)
        }
        return URL(string: String(meta4.dropLast(6)))!
    }

    private func update(_ item: DownloadProgress) {
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx] = item
        } else {
            items.append(item)
        }
    }

    private func finish(id: String, result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            update(
                DownloadProgress(
                    id: id, label: items.first(where: { $0.id == id })?.label ?? id,
                    fraction: 1, bytesDownloaded: 0, bytesTotal: 0, state: .done))
            continuationHandlers[id]?.resume(returning: url)
        case .failure(let error):
            update(
                DownloadProgress(
                    id: id, label: items.first(where: { $0.id == id })?.label ?? id,
                    fraction: 0, bytesDownloaded: 0, bytesTotal: 0, state: .failed))
            continuationHandlers[id]?.resume(throwing: error)
        }
        continuationHandlers[id] = nil
        tasks[id] = nil
    }

    fileprivate func progress(taskID: Int, written: Int64, expected: Int64) {
        guard let meta = destinations[taskID] else { return }
        let total = expected > 0 ? expected : 0
        update(
            DownloadProgress(
                id: meta.id, label: items.first(where: { $0.id == meta.id })?.label ?? meta.id,
                fraction: total > 0 ? Double(written) / Double(total) : 0,
                bytesDownloaded: written, bytesTotal: total, state: .running))
        updateGroup(meta.group) { g in
            g.inFlightBytes = written
            g.state = .running
        }
        refreshTimeLeft()
    }

    fileprivate func completed(taskID: Int, tmp: URL) {
        guard let meta = destinations[taskID] else { return }
        do {
            try? FileManager.default.removeItem(at: meta.dest)
            try FileManager.default.createDirectory(
                at: meta.dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: tmp, to: meta.dest)
            if let expected = meta.sha256, expected.count == 64 {
                updateGroup(meta.group) { $0.state = .verifying }
                let dest = meta.dest
                Task.detached(priority: .utility) {
                    let ok = (try? verifySHA256(file: dest, expected: expected)) ?? false
                    await MainActor.run {
                        if ok {
                            self.finish(id: meta.id, result: .success(dest))
                        } else {
                            try? FileManager.default.removeItem(at: dest)
                            self.finish(id: meta.id, result: .failure(URLError(.cannotDecodeContentData)))
                        }
                    }
                }
                return
            }
            finish(id: meta.id, result: .success(meta.dest))
        } catch {
            finish(id: meta.id, result: .failure(error))
        }
    }

    fileprivate func failed(taskID: Int, error: Error) {
        guard let meta = destinations[taskID] else { return }
        if let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            resumeData[meta.id] = resume
        }
        finish(id: meta.id, result: .failure(error))
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskID = downloadTask.taskIdentifier
        // The system deletes `location` when this returns, so move it first.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.moveItem(at: location, to: keep)
        Task { @MainActor in self.completed(taskID: taskID, tmp: keep) }
    }

    nonisolated func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor in
            self.progress(taskID: taskID, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let taskID = task.taskIdentifier
        Task { @MainActor in self.failed(taskID: taskID, error: error) }
    }
}

private func verifySHA256(file: URL, expected: String) throws -> Bool {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hasher = SHA256()
    while autoreleasepool(invoking: {
        let chunk = try? handle.read(upToCount: 4 * 1024 * 1024)
        if let chunk, !chunk.isEmpty {
            hasher.update(data: chunk)
            return true
        }
        return false
    }) {}
    let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    return hex == expected.lowercased()
}
