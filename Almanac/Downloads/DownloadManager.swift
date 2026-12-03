import Foundation
import os

/// One user-visible download (a whole model, or one Library item), made of one or more files.
struct DownloadGroup: Identifiable, Hashable, Sendable {
    enum State: String, Sendable { case running, waiting, paused, verifying, done, failed }
    var id: String
    var label: String
    var totalBytes: Int64
    var completedBytes: Int64 = 0
    var inFlightBytes: Int64 = 0
    var state: State = .running
    var error: String?
    /// Why it is `.waiting`: "Waiting for connection" or "Reconnecting…".
    var note: String?
    /// How much of the file has been checked while `.verifying`.
    var verifiedFraction: Double?

    /// Cancel asks first once this much would be lost.
    static let confirmCancelBytes: Int64 = 100_000_000

    var downloadedBytes: Int64 { completedBytes + inFlightBytes }
    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }

    /// Downloading, waiting for a connection, or checking the file.
    var isActive: Bool { state == .running || state == .waiting || state == .verifying }
    /// Started and not finished: active or paused.
    var isUnfinished: Bool { isActive || state == .paused }

    /// What a progress bar shows: download progress, or how far the check has got.
    var barFraction: Double { state == .verifying ? (verifiedFraction ?? 1) : fraction }

    /// "Paused · 12.3 GB of 52.7 GB", "Waiting for connection · …", "Verifying… 40%".
    var statusText: String {
        let progress = Format.progress(downloadedBytes, of: totalBytes)
        switch state {
        case .paused: return "Paused · \(progress)"
        case .waiting: return "\(note ?? "Waiting for connection") · \(progress)"
        case .verifying: return verifiedFraction.map { "Verifying… \(Int($0 * 100))%" } ?? "Verifying…"
        case .failed: return error ?? "The download didn't finish."
        case .running, .done: return progress
        }
    }
}

/// Runs every download in the app (models, Library files, map packs): each file is fetched with
/// HTTP ranges into a `.partial` file under Application Support, so pausing, quitting, a crash or
/// a restart continues where it left off; lost connections are waited out; files with a SHA-256
/// are checked before they are used; and the Mac stays awake while anything downloads.
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    private static let log = Logger(subsystem: "io.github.maxmusing.almanac", category: "downloads")

    @Published var groups: [DownloadGroup] = [] {
        didSet { updateKeepAwake() }
    }
    /// "About 12 min left" for everything downloading, smoothed and rate-limited by `DownloadETA`.
    @Published var timeLeft: String?

    /// Server errors are retried this many times in a row; lost connections are waited out for as long as it takes.
    var maxAttempts = 8

    private let downloader: RangeDownloader
    private let network: NetworkMonitor
    private let recordsURL: URL
    private let stagingDirectory: URL
    /// Asks Kiwix which file to download and the SHA-256 it publishes for it.
    private let metadataSession: URLSession
    private var records: [DownloadRecord] = []
    private var lastRecordSave = Date.distantPast
    private var flows: [String: Task<Void, Never>] = [:]
    private var flowTokens: [String: UUID] = [:]
    private var activity: (any NSObjectProtocol)?
    private var eta = DownloadETA()
    private var etaGroupIDs: [String] = []

    init(
        downloader: RangeDownloader = .shared, network: NetworkMonitor = .shared,
        recordsURL: URL = AppPaths.downloads.appendingPathComponent("active.json"),
        stagingDirectory: URL = AppPaths.downloads, metadataSession: URLSession = .shared
    ) {
        self.downloader = downloader
        self.network = network
        self.recordsURL = recordsURL
        self.stagingDirectory = stagingDirectory
        self.metadataSession = metadataSession
    }

    struct Summary: Equatable {
        var title: String
        var detail: String
        var fraction: Double
        var failed: Bool
        var paused = false
        /// The downloads the card's Pause, Resume and Cancel act on.
        var groupIDs: [String] = []
    }

    /// What the sidebar shows: active downloads combined, else paused ones, else the first failure.
    var summary: Summary? {
        let active = groups.filter(\.isActive)
        let paused = groups.filter { $0.state == .paused }
        if let failed = groups.first(where: { $0.state == .failed }), active.isEmpty {
            return Summary(
                title: "Download stopped", detail: "\(failed.label) · \(failed.error ?? "Check your connection.")",
                fraction: failed.fraction, failed: true, groupIDs: [failed.id])
        }
        if active.isEmpty, !paused.isEmpty {
            let total = paused.reduce(Int64(0)) { $0 + $1.totalBytes }
            let done = paused.reduce(Int64(0)) { $0 + $1.downloadedBytes }
            return Summary(
                title: paused.count == 1 ? paused[0].label : "\(paused.count) downloads",
                detail: "Paused · " + Format.progress(done, of: total),
                fraction: total > 0 ? Double(done) / Double(total) : 0, failed: false, paused: true,
                groupIDs: paused.map(\.id))
        }
        guard !active.isEmpty else { return nil }
        let total = active.reduce(Int64(0)) { $0 + $1.totalBytes }
        let done = active.reduce(Int64(0)) { $0 + $1.downloadedBytes }
        let title = active.count == 1 ? "Downloading \(active[0].label)" : "Downloading \(active.count) items"
        var detail = Format.progress(done, of: total)
        if active.allSatisfy({ $0.state == .verifying }) {
            detail = "Verifying…"
        } else if active.allSatisfy({ $0.state == .waiting }) {
            detail = "\(active[0].note ?? "Waiting for connection") · \(detail)"
        } else if let timeLeft, total > done {
            detail += " · " + timeLeft
        }
        return Summary(
            title: title, detail: detail, fraction: total > 0 ? Double(done) / Double(total) : 0,
            failed: false, groupIDs: active.map(\.id))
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
            g.note = nil
            g.verifiedFraction = nil
            // Keep showing what a paused download had until its files report in again.
            g.inFlightBytes = g.downloadedBytes
            g.completedBytes = 0
        } create: {
            DownloadGroup(id: id, label: label, totalBytes: totalBytes)
        }
    }

    func finishGroup(id: String, error: Error?) {
        if let error, Self.isCancellation(error) {
            // Paused, or about to be cancelled: keep what's there for Resume.
            updateGroup(id) { g in
                g.state = .paused
                g.note = nil
                g.verifiedFraction = nil
            }
            syncRecord(id)
            saveRecords()
            refreshTimeLeft()
            return
        }
        updateGroup(id) { g in
            g.note = nil
            g.verifiedFraction = nil
            if let error {
                g.state = .failed
                g.error = Self.describe(error)
            } else {
                g.state = .done
                g.completedBytes = g.totalBytes
                g.inFlightBytes = 0
            }
        }
        if let error {
            Self.log.error("Download \(id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            syncRecord(id)
            saveRecords()
        } else {
            forget(id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.groups.removeAll { $0.id == id && $0.state == .done }
            }
        }
        refreshTimeLeft()
    }

    func dismissFailed() {
        groups.removeAll { $0.state == .failed }
    }

    /// Plain words for why a download stopped.
    nonisolated static func describe(_ error: Error) -> String {
        if let failure = error as? DownloadFailure {
            switch failure {
            case .damaged: return "The download was damaged. Try again."
            case .sourceChanged: return "The file changed on the server. Try again."
            case .http(let status) where status == 404 || status == 410: return "This file isn't available right now."
            case .http: return "The server had a problem. Try again later."
            case .noChecksum: return "This file couldn't be checked, so it wasn't kept. Try again later."
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: return "You're offline. It continues when you retry."
            case NSURLErrorTimedOut: return "The server stopped responding."
            case NSURLErrorCannotDecodeContentData: return "The download was damaged. Try again."
            default: break
            }
        }
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC))
        {
            return "This Mac is out of space. Free some up and try again."
        }
        return ns.localizedDescription
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Errors worth waiting out and retrying: lost connections and busy servers.
    nonisolated static func isTransient(_ error: Error) -> Bool {
        if case .http(let status)? = error as? DownloadFailure { return status == 408 || status == 429 || status >= 500 }
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        return [
            NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
            NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
            NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed, NSURLErrorSecureConnectionFailed,
            NSURLErrorCallIsActive,
        ].contains(ns.code)
    }

    private nonisolated static func isOffline(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain
            && [NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff].contains(ns.code)
    }

    private func updateGroup(_ id: String, _ change: (inout DownloadGroup) -> Void, create: (() -> DownloadGroup)? = nil) {
        if let i = groups.firstIndex(where: { $0.id == id }) {
            change(&groups[i])
        } else if var g = create?() {
            change(&g)
            groups.append(g)
        }
    }

    // MARK: Pause, resume, cancel

    /// Runs `work` as download `id`, so it can be paused and cancelled. Returns false when that
    /// download is already going. After a pause, the new run starts once the old one has stopped.
    @discardableResult
    func run(_ id: String, _ work: @escaping @MainActor () async -> Void) -> Bool {
        let previous = flows[id]
        if let previous, !previous.isCancelled { return false }
        let token = UUID()
        flowTokens[id] = token
        flows[id] = Task { [weak self] in
            await previous?.value
            await work()
            guard let self, self.flowTokens[id] == token else { return }
            self.flows[id] = nil
            self.flowTokens[id] = nil
        }
        return true
    }

    /// Stops a download and keeps what it has, for Resume (also after a relaunch).
    func pause(_ id: String) {
        guard let g = group(id), g.isActive else { return }
        updateGroup(id) { g in
            g.state = .paused
            g.note = nil
            g.verifiedFraction = nil
        }
        if let i = records.firstIndex(where: { $0.id == id }) { records[i].userPaused = true }
        flows[id]?.cancel()
        syncRecord(id)
        saveRecords()
        refreshTimeLeft()
    }

    /// Stops a download and deletes its partial files. Finished files that belong to other
    /// things (a model's other shards, shared map fonts) are the caller's to remove.
    func cancel(_ id: String) async {
        if let flow = flows[id] {
            flow.cancel()
            await flow.value
        }
        if let record = record(id) {
            for url in record.cancelDebris(staging: stagingDirectory) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        forget(id)
        groups.removeAll { $0.id == id }
        refreshTimeLeft()
    }

    // MARK: Records kept across launches

    func record(_ id: String) -> DownloadRecord? { records.first { $0.id == id } }

    /// Keeps `record` across launches, or marks a kept one as running again.
    func remember(_ record: DownloadRecord) {
        if let i = records.firstIndex(where: { $0.id == record.id }) {
            records[i].label = record.label
            records[i].userPaused = false
            for file in record.files where !records[i].files.contains(file) { records[i].files.append(file) }
        } else {
            records.append(record)
        }
        saveRecords()
    }

    func forget(_ id: String) {
        guard records.contains(where: { $0.id == id }) else { return }
        records.removeAll { $0.id == id }
        saveRecords()
    }

    /// Loads the downloads the last run left unfinished and shows them as paused.
    func restore() -> [DownloadRecord] {
        records = DownloadRecordStore.load(recordsURL)
        for r in records where group(r.id) == nil {
            var g = DownloadGroup(id: r.id, label: r.label, totalBytes: r.totalBytes)
            g.completedBytes = min(r.downloadedBytes, r.totalBytes)
            g.state = .paused
            groups.append(g)
        }
        return records
    }

    /// Stores how far every download has got, e.g. when Almanac quits.
    func saveProgress() {
        for record in records { syncRecord(record.id) }
        saveRecords()
    }

    func saveRecords() {
        lastRecordSave = Date()
        DownloadRecordStore.save(records, to: recordsURL)
    }

    private func syncRecord(_ id: String) {
        guard let i = records.firstIndex(where: { $0.id == id }), let g = group(id) else { return }
        records[i].downloadedBytes = g.downloadedBytes
        records[i].totalBytes = g.totalBytes
    }

    private func noteFile(_ url: URL, group id: String) {
        guard let i = records.firstIndex(where: { $0.id == id }), !records[i].files.contains(url.path) else { return }
        records[i].files.append(url.path)
        saveRecords()
    }

    // MARK: Keeping the Mac awake

    private func updateKeepAwake() {
        let busy = groups.contains(where: \.isActive)
        if busy, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Downloading to Almanac")
        } else if !busy, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    // MARK: Files

    /// Downloads one file of group `group` to `destination`, continuing a partial download when
    /// there is one, and checks it against `sha256` when given. `expectedBytes` is treated as exact
    /// only alongside a hash (both pinned together); otherwise it only feeds the progress.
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
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            updateGroup(groupID) { $0.completedBytes += expectedBytes ?? 0 }
            return destination
        }
        noteFile(destination, group: groupID)
        let hash = sha256.flatMap { $0.count == 64 ? $0.lowercased() : nil }
        let exact = hash != nil ? expectedBytes : nil
        let downloader = downloader
        let partial = try await withRetries(group: groupID) {
            try await downloader.fetch(url, to: destination, exactBytes: exact, sha256: hash) { written in
                Task { @MainActor in self.progress(group: groupID, written: written) }
            }
        }
        if let hash {
            updateGroup(groupID) { g in
                g.state = .verifying
                g.verifiedFraction = 0
            }
            let ok = try await FileHasher.verify(partial, sha256: hash) { fraction in
                Task { @MainActor in
                    self.updateGroup(groupID) { if $0.state == .verifying { $0.verifiedFraction = fraction } }
                }
            }
            guard ok else {
                Self.log.error("\(destination.lastPathComponent, privacy: .public) didn't match its SHA-256")
                RangeDownloader.removePartial(for: destination)
                throw DownloadFailure.damaged
            }
        }
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: partial, to: destination)
        try? fm.removeItem(at: RangeDownloader.sidecarURL(for: destination))
        let size = RangeDownloader.fileSize(destination)
        updateGroup(groupID) { g in
            g.completedBytes += expectedBytes ?? size
            g.inFlightBytes = 0
            g.verifiedFraction = nil
            if g.state == .verifying { g.state = .running }
        }
        return destination
    }

    /// Runs `attempt` until it succeeds: a lost connection shows "Waiting for connection" and
    /// continues when it's back; server hiccups are retried with backoff, then reported.
    private func withRetries<T: Sendable>(group id: String, _ attempt: () async throws -> T) async throws -> T {
        var failures = 0
        while true {
            try Task.checkCancellation()
            let before = group(id)?.downloadedBytes ?? 0
            do {
                let value = try await attempt()
                updateGroup(id) { g in
                    if g.state == .waiting { g.state = .running }
                    g.note = nil
                }
                return value
            } catch {
                if Task.isCancelled || Self.isCancellation(error) { throw CancellationError() }
                guard Self.isTransient(error) else { throw error }
                let offline = !network.isOnline || Self.isOffline(error)
                if (group(id)?.downloadedBytes ?? 0) > before { failures = 0 }
                failures += 1
                if !offline && failures > maxAttempts { throw error }
                Self.log.info("Download \(id, privacy: .public) waiting to retry: \(String(describing: error), privacy: .public)")
                updateGroup(id) { g in
                    g.state = .waiting
                    g.note = offline ? "Waiting for connection" : "Reconnecting…"
                }
                refreshTimeLeft()
                try await network.waitBeforeRetry(seconds: NetworkMonitor.backoff(attempt: failures))
                updateGroup(id) { g in
                    if g.state == .waiting { g.state = .running }
                    g.note = nil
                }
            }
        }
    }

    private func progress(group id: String, written: Int64) {
        updateGroup(id) { g in
            g.inFlightBytes = written
            if g.state == .waiting {
                g.state = .running
                g.note = nil
            }
        }
        if Date().timeIntervalSince(lastRecordSave) > 5, records.contains(where: { $0.id == id }) {
            syncRecord(id)
            saveRecords()
        }
        refreshTimeLeft()
    }

    // MARK: Models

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
        // Progress covers the whole model, so a resumed download picks up where the bar left off.
        let missingBytes = missing.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        beginGroup(id: model.id, label: model.name, totalBytes: model.bytes)
        updateGroup(model.id) { g in
            g.completedBytes = max(0, model.bytes - missingBytes)
            g.inFlightBytes = 0
        }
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
            guard model.missingFiles(in: destRoot).isEmpty else { throw DownloadFailure.damaged }
            try Data().write(to: ready)
            finishGroup(id: model.id, error: nil)
            return destRoot
        } catch {
            finishGroup(id: model.id, error: error)
            throw error
        }
    }

    // MARK: Library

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

    struct KiwixSource {
        var url: URL
        var bytes: Int64?
        var sha256: String?
        /// Kept from an earlier run rather than looked up now.
        var remembered: Bool
    }

    /// The newest edition of a Library file, verified, in the Library folder. With `update`, it
    /// downloads even when an edition is already there and returns the verified file still in
    /// staging (`<file>.zim.new`), for `LibraryEditionFiles.replace` to check and swap in.
    func downloadKiwix(name: String, flavour: String, label: String, bytes: Int64, itemID: String, update: Bool = false)
        async throws -> URL
    {
        if !update, let existing = Self.existingZim(named: name, flavour: flavour) {
            return existing
        }
        beginGroup(id: itemID, label: label, totalBytes: bytes)
        do {
            var source = try await kiwixSource(itemID: itemID, name: name, flavour: flavour, fresh: false)
            let downloaded: URL
            do {
                downloaded = try await downloadKiwixFile(source, itemID: itemID, label: label, fallbackBytes: bytes)
            } catch DownloadFailure.http(let status) where source.remembered && (status == 404 || status == 410) {
                // The edition it started on is gone from the server; get the current one.
                RangeDownloader.removePartial(for: kiwixStaging(source.url))
                source = try await kiwixSource(itemID: itemID, name: name, flavour: flavour, fresh: true)
                downloaded = try await downloadKiwixFile(source, itemID: itemID, label: label, fallbackBytes: bytes)
            }
            // Kept past this download's record, so a drive made from this Mac can carry it.
            if let hash = KiwixChecksum.validSHA256(source.sha256) {
                LibrarySourceStore.remember(
                    LibrarySource(url: source.url, sha256: hash, bytes: source.bytes), forFile: source.url.lastPathComponent,
                    library: AppPaths.library)
            }
            if update {
                finishGroup(id: itemID, error: nil)
                return downloaded
            }
            let finalURL = AppPaths.library.appendingPathComponent(source.url.lastPathComponent)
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

    private func kiwixStaging(_ url: URL) -> URL {
        stagingDirectory.appendingPathComponent(url.lastPathComponent + ".new")
    }

    private func downloadKiwixFile(_ source: KiwixSource, itemID: String, label: String, fallbackBytes: Int64)
        async throws -> URL
    {
        // Never kept unchecked: no valid SHA-256, no download.
        guard let hash = KiwixChecksum.validSHA256(source.sha256) else { throw DownloadFailure.noChecksum }
        if let exact = source.bytes { updateGroup(itemID) { $0.totalBytes = exact } }
        return try await download(
            id: itemID, label: label, group: itemID, from: source.url, to: kiwixStaging(source.url),
            expectedBytes: source.bytes ?? fallbackBytes, sha256: hash)
    }

    /// The file to download, with the size and SHA-256 Kiwix publishes for it. A download that was
    /// already under way keeps its file, so a newer edition doesn't strand the partial. Fails with
    /// `.noChecksum` when Kiwix has no valid SHA-256 for it.
    func kiwixSource(itemID: String, name: String, flavour: String, fresh: Bool) async throws -> KiwixSource {
        var stale: URL?
        if !fresh, let r = record(itemID), let url = r.sourceURL, KiwixURLPolicy.isAllowedFile(url) {
            if let remembered = r.sourceSHA256 {
                guard let hash = KiwixChecksum.validSHA256(remembered) else { throw DownloadFailure.noChecksum }
                return KiwixSource(url: url, bytes: r.sourceBytes, sha256: hash, remembered: true)
            }
            // Started by an older version that went ahead without a hash: look it up now.
            let file = ResolvedKiwixFile(file: url, meta4: URL(string: url.absoluteString + ".meta4"))
            do {
                let info = try await checksum(for: file, group: itemID)
                rememberSource(file.file, info: info, itemID: itemID)
                return KiwixSource(url: url, bytes: info.bytes ?? r.sourceBytes, sha256: info.sha256, remembered: true)
            } catch DownloadFailure.noChecksum {
                // That edition may be gone from the server; look up the current one.
                stale = url
            }
        }
        let session = metadataSession
        let resolved = try await withRetries(group: itemID) {
            try await Self.resolveKiwixURL(name: name, flavour: flavour, session: session)
        }
        if let stale, stale != resolved.file { RangeDownloader.removePartial(for: kiwixStaging(stale)) }
        let info = try await checksum(for: resolved, group: itemID)
        rememberSource(resolved.file, info: info, itemID: itemID)
        return KiwixSource(url: resolved.file, bytes: info.bytes, sha256: info.sha256, remembered: false)
    }

    private func rememberSource(_ file: URL, info: KiwixChecksum.Info, itemID: String) {
        guard let i = records.firstIndex(where: { $0.id == itemID }) else { return }
        records[i].sourceURL = file
        records[i].sourceBytes = info.bytes ?? records[i].sourceBytes
        records[i].sourceSHA256 = info.sha256
        saveRecords()
    }

    /// The size and SHA-256 Kiwix publishes for `file`, waiting out lost connections and busy
    /// servers like the download itself. Throws `.noChecksum` when there is no valid hash.
    private func checksum(for file: ResolvedKiwixFile, group id: String) async throws -> KiwixChecksum.Info {
        let session = metadataSession
        var info: KiwixChecksum.Info
        do {
            info = try await withRetries(group: id) {
                try await KiwixChecksum.fetch(for: file.file, meta4: file.meta4, session: session)
            }
        } catch {
            if Self.isCancellation(error) { throw error }
            Self.log.error(
                "No SHA-256 for \(file.file.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            throw DownloadFailure.noChecksum
        }
        guard let hash = KiwixChecksum.validSHA256(info.sha256) else {
            Self.log.error("No valid SHA-256 published for \(file.file.lastPathComponent, privacy: .public)")
            throw DownloadFailure.noChecksum
        }
        info.sha256 = hash
        return info
    }

    nonisolated static func resolveKiwixURL(name: String, flavour: String, session: URLSession) async throws
        -> ResolvedKiwixFile
    {
        let query = "https://opds.library.kiwix.org/catalog/v2/entries?count=5&name=\(name)"
        let (data, _) = try await session.data(from: URL(string: query)!)
        let xml = String(data: data, encoding: .utf8) ?? ""
        if let found = try kiwixFile(inOPDS: xml, flavour: flavour) { return found }
        if name == "wikipedia_en_100" {
            let file = "https://download.kiwix.org/zim/wikipedia/wikipedia_en_100_full_2026-11.zim"
            return ResolvedKiwixFile(file: URL(string: file)!, meta4: URL(string: file + ".meta4"))
        }
        throw URLError(.badURL)
    }

    /// The Library file an OPDS feed points at, preferring `flavour`. Only https links on kiwix.org
    /// whose file name is safe to save count; nil when there are none.
    nonisolated static func kiwixFile(inOPDS xml: String, flavour: String) throws -> ResolvedKiwixFile? {
        let pattern = #"href="(https://[^"]+\.zim\.meta4)""#
        let re = try NSRegularExpression(pattern: pattern)
        let hrefs = re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap {
            Range($0.range(at: 1), in: xml).map { String(xml[$0]) }
        }
        let allowed = hrefs.filter { href in
            guard let meta4 = URL(string: href), let file = URL(string: String(href.dropLast(6))) else { return false }
            return KiwixURLPolicy.isAllowedSource(meta4) && KiwixURLPolicy.isAllowedFile(file)
        }
        let preferred = allowed.first { flavour.isEmpty || $0.contains("_\(flavour)_") || $0.contains("_\(flavour).") }
        guard let meta4 = preferred ?? allowed.first else { return nil }
        return ResolvedKiwixFile(file: URL(string: String(meta4.dropLast(6)))!, meta4: URL(string: meta4))
    }
}

struct ResolvedKiwixFile: Equatable, Sendable {
    var file: URL
    var meta4: URL?
}

/// Where a Library download may come from, and what its file may be called (it becomes a path in
/// the Library folder). Redirects to mirrors happen inside the download and aren't checked here.
enum KiwixURLPolicy {
    /// https on kiwix.org or one of its subdomains (the feed points at lb.download.kiwix.org).
    static func isAllowedSource(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "kiwix.org" || host.hasSuffix(".kiwix.org")
    }

    /// Letters, digits, `.`, `_` and `-`, ending in `.zim`.
    static func isAllowedFileName(_ name: String) -> Bool {
        name.range(of: #"\A[A-Za-z0-9._-]+\.zim\z"#, options: .regularExpression) != nil
    }

    /// An allowed source whose last path component is an allowed file name.
    static func isAllowedFile(_ url: URL) -> Bool {
        isAllowedSource(url) && isAllowedFileName(url.lastPathComponent)
    }
}
