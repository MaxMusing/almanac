import Combine
import Foundation

/// Watches every download (it only reads `DownloadManager.groups`) to learn this Mac's usual
/// download speed, `MeasuredSpeed`, which it keeps in preferences for onboarding's estimates.
@MainActor
final class DownloadActivity: ObservableObject {
    /// The learned speed is written out at most this often while downloads run, and when they stop.
    static let saveInterval: TimeInterval = 60

    private(set) var speed: MeasuredSpeed
    private let save: @MainActor (MeasuredSpeed) -> Void
    private var eta = DownloadETA()
    private var sampledIDs: [String] = []
    private var recorder = MeasuredSpeed.Recorder()
    private var lastSave: Date?
    private var unsaved = false
    private var subscription: AnyCancellable?

    /// - Parameters:
    ///   - speed: what was learned before (from preferences).
    ///   - save: keeps what's learned (in preferences).
    init(downloads: DownloadManager, speed: MeasuredSpeed?, save: @escaping @MainActor (MeasuredSpeed) -> Void) {
        self.speed = speed ?? MeasuredSpeed()
        self.save = save
        // `groups` is published from the main actor, as it changes.
        subscription = downloads.$groups.sink { [weak self] groups in
            MainActor.assumeIsolated { self?.update(groups, at: Date()) }
        }
    }

    convenience init(downloads: DownloadManager, preferences: PreferencesStore) {
        self.init(downloads: downloads, speed: preferences.prefs.downloadSpeed) { [weak preferences] speed in
            preferences?.prefs.downloadSpeed = speed
        }
    }

    /// Feeds the combined progress of everything downloading to the speed measurement.
    func update(_ groups: [DownloadGroup], at now: Date) {
        let running = groups.filter { $0.state == .running }
        let ids = running.map(\.id)
        if ids.isEmpty {
            eta = DownloadETA()
            sampledIDs = []
            _ = recorder.record(nil, at: now, into: &speed)
            flush(at: now)
            return
        }
        if ids != sampledIDs {
            // Bytes from a download that just joined or left would read as a burst of speed.
            eta.restartSampling()
            sampledIDs = ids
        }
        eta.sample(
            downloaded: running.reduce(0) { $0 + $1.downloadedBytes },
            total: running.reduce(0) { $0 + $1.totalBytes }, at: now)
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
