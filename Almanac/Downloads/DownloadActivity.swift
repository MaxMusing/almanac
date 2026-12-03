import Combine
import Foundation

/// Watches every download (it only reads `DownloadManager.groups`) and shows them as people see
/// them: one `ItemDownload` per model or Library item, however many files it has, with one time
/// left for everything going. It also learns this Mac's usual download speed, `MeasuredSpeed`,
/// which it keeps in preferences for onboarding's estimates.
@MainActor
final class DownloadActivity: ObservableObject {
    /// The learned speed is written out at most this often while downloads run, and when they stop.
    static let saveInterval: TimeInterval = 60

    /// Every download as an item, in the order they started.
    @Published private(set) var items: [ItemDownload] = []
    /// "About 12 min left" for every item downloading, smoothed and rate-limited by `DownloadETA`.
    /// Set directly only by the UI tour.
    @Published var timeLeft: String?

    private(set) var speed: MeasuredSpeed
    private let catalog: Catalog
    private let existing: @MainActor (CatalogZimVariant) -> Bool
    private let save: @MainActor (MeasuredSpeed) -> Void
    private var eta = DownloadETA()
    private var sampledIDs: [String] = []
    private var recorder = MeasuredSpeed.Recorder()
    private var lastSave: Date?
    private var unsaved = false
    /// Which files of an item made of several are on this Mac, looked up again only when a
    /// download starts, stops or changes state, not on every progress tick.
    private var onDisk: [String: Bool] = [:]
    private var diskKey: [String] = []
    private var subscription: AnyCancellable?

    /// - Parameters:
    ///   - existing: whether a Library file is on this Mac.
    ///   - speed: what was learned before (from preferences).
    ///   - save: keeps what's learned (in preferences).
    init(
        downloads: DownloadManager, catalog: Catalog, existing: @escaping @MainActor (CatalogZimVariant) -> Bool,
        speed: MeasuredSpeed?, save: @escaping @MainActor (MeasuredSpeed) -> Void
    ) {
        self.catalog = catalog
        self.existing = existing
        self.speed = speed ?? MeasuredSpeed()
        self.save = save
        // `groups` is published from the main actor, as it changes.
        subscription = downloads.$groups.sink { [weak self] groups in
            MainActor.assumeIsolated { self?.update(groups, at: Date()) }
        }
    }

    convenience init(downloads: DownloadManager, preferences: PreferencesStore, catalog: Catalog) {
        self.init(
            downloads: downloads, catalog: catalog, existing: { AppState.onDisk($0) }, speed: preferences.prefs.downloadSpeed
        ) { [weak preferences] speed in
            preferences?.prefs.downloadSpeed = speed
        }
    }

    /// The download of a model or Library item, by catalog id.
    func item(_ id: String) -> ItemDownload? { items.first { $0.id == id } }

    /// What the sidebar shows: items going combined, else paused ones, else the first failure.
    var summary: DownloadManager.Summary? { Self.summary(items, timeLeft: timeLeft) }

    static func summary(_ items: [ItemDownload], timeLeft: String?) -> DownloadManager.Summary? {
        let active = items.filter(\.isActive)
        let paused = items.filter { $0.state == .paused }
        if let failed = items.first(where: { $0.state == .failed }), active.isEmpty {
            return DownloadManager.Summary(
                title: "Download stopped", detail: "\(failed.title) · \(failed.error ?? "Check your connection.")",
                fraction: failed.fraction, failed: true, groupIDs: failed.groupIDs)
        }
        if active.isEmpty, !paused.isEmpty {
            let total = paused.reduce(Int64(0)) { $0 + $1.totalBytes }
            let done = paused.reduce(Int64(0)) { $0 + $1.downloadedBytes }
            return DownloadManager.Summary(
                title: paused.count == 1 ? paused[0].title : "\(paused.count) downloads",
                detail: "Paused · " + Format.progress(done, of: total), fraction: fraction(done, of: total), failed: false,
                paused: true, groupIDs: paused.flatMap(\.groupIDs))
        }
        guard !active.isEmpty else { return nil }
        let total = active.reduce(Int64(0)) { $0 + $1.totalBytes }
        let done = active.reduce(Int64(0)) { $0 + $1.downloadedBytes }
        let title = active.count == 1 ? "Downloading \(active[0].title)" : "Downloading \(active.count) items"
        var detail = Format.progress(done, of: total)
        if active.allSatisfy({ $0.state == .verifying }) {
            detail = "Verifying…"
        } else if active.allSatisfy({ $0.state == .waiting }) {
            detail = "\(active[0].note ?? "Waiting for connection") · \(detail)"
        } else if total > done, active.contains(where: { $0.state == .running }) {
            detail += " · " + (timeLeft ?? "Estimating time…")
        }
        return DownloadManager.Summary(
            title: title, detail: detail, fraction: fraction(done, of: total), failed: false,
            groupIDs: active.flatMap(\.groupIDs))
    }

    private static func fraction(_ done: Int64, of total: Int64) -> Double {
        total > 0 ? min(1, max(0, Double(done) / Double(total))) : 0
    }

    /// Rebuilds the items and feeds the combined progress of the ones going to the time-left
    /// estimate and the speed measurement.
    func update(_ groups: [DownloadGroup], at now: Date) {
        let key = groups.map { "\($0.id)|\($0.state.rawValue)" }
        if key != diskKey {
            diskKey = key
            onDisk = [:]
        }
        let next = ItemDownload.items(groups, catalog: catalog) { [self] variant in
            let file = variant.filePrefix
            if let known = onDisk[file] { return known }
            let here = existing(variant)
            onDisk[file] = here
            return here
        }
        if next != items { items = next }

        let running = next.filter { $0.state == .running }
        let ids = running.map(\.id)
        if ids.isEmpty {
            eta = DownloadETA()
            sampledIDs = []
            if timeLeft != nil, !next.contains(where: \.isActive) { timeLeft = nil }
            _ = recorder.record(nil, at: now, into: &speed)
            flush(at: now)
            return
        }
        if ids != sampledIDs {
            // Bytes from an item that just joined or left would read as a burst of speed.
            eta.restartSampling()
            sampledIDs = ids
        }
        eta.sample(
            downloaded: running.reduce(0) { $0 + $1.downloadedBytes },
            total: running.reduce(0) { $0 + $1.totalBytes }, at: now)
        if timeLeft != eta.label { timeLeft = eta.label }
        if recorder.record(eta.measuredBytesPerSecond, at: now, into: &speed) {
            unsaved = true
            if now.timeIntervalSince(lastSave ?? .distantPast) >= Self.saveInterval { flush(at: now) }
        }
    }

    private func flush(at now: Date) {
        guard unsaved else { return }
        unsaved = false
        lastSave = now
        save(speed)
    }
}
