import Combine
import Foundation
import Sparkle
import SwiftUI

/// App updates through Sparkle, for release builds only.
///
/// Debug builds and builds without an update key (`make build`, forks) never start the updater,
/// so they make no network requests; their "Check for Updates…" is shown but disabled. Release
/// builds check for updates in the background once a day (`SUEnableAutomaticChecks` in Info.plist;
/// Settings › Updates turns it off), and nothing is installed without the user.
@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false
    @Published private var checksAutomatically = false
    /// What Settings › Updates says: checking, up to date, a new version, and when it last looked.
    @Published private(set) var status: UpdateStatus
    private var controller: SPUStandardUpdaterController?

    var isAvailable: Bool { controller != nil }

    /// Background update checks, for a Settings toggle. Sparkle stores the choice in user defaults.
    var automaticallyChecksForUpdates: Bool {
        get { checksAutomatically }
        set {
            guard let controller else { return }
            controller.updater.automaticallyChecksForUpdates = newValue
            checksAutomatically = controller.updater.automaticallyChecksForUpdates
        }
    }

    init(bundle: Bundle = .main) {
        let enabled = Self.updatesEnabled(in: bundle)
        status = UpdateStatus(isAvailable: enabled)
        super.init()
        guard enabled else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .removeDuplicates()
            .assign(to: &$checksAutomatically)
        status.lastChecked = controller.updater.lastUpdateCheckDate
    }

    /// A user-initiated check: Sparkle shows its own window with the result, and the Updates
    /// section follows along.
    func checkForUpdates() {
        guard let controller, controller.updater.canCheckForUpdates else { return }
        status.isChecking = true
        controller.checkForUpdates(nil)
    }

    nonisolated static func updatesEnabled(in bundle: Bundle) -> Bool {
        #if DEBUG
            return false
        #else
            let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
            return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        #endif
    }

    /// The UI tour shows a release build's Updates section in a Debug build; `nil` goes back to
    /// the real state.
    func simulate(_ simulated: UpdateStatus?) {
        status = simulated ?? UpdateStatus(isAvailable: isAvailable, lastChecked: controller?.updater.lastUpdateCheckDate)
        canCheckForUpdates = simulated.map { !$0.isChecking } ?? (controller?.updater.canCheckForUpdates ?? false)
        checksAutomatically = simulated != nil || (controller?.updater.automaticallyChecksForUpdates ?? false)
    }

    // MARK: SPUUpdaterDelegate

    // Sparkle calls its delegate on the main thread.

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated { status.result = .available(version: version) }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { status.result = .upToDate }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        let outcome = UpdateStatus.CycleOutcome(error: error)
        MainActor.assumeIsolated {
            status.finishCycle(outcome, lastChecked: controller?.updater.lastUpdateCheckDate ?? Date())
        }
    }
}

/// The Updates section's status line, kept apart from Sparkle so it can be tested.
struct UpdateStatus: Equatable {
    enum Result: Equatable {
        case none
        case upToDate
        case available(version: String)
        case failed
    }

    /// How one of Sparkle's update cycles ended.
    enum CycleOutcome: Equatable {
        case finished
        case noUpdate
        case canceled
        case failed

        // Sparkle's SUError codes (SUErrors.h).
        static let noUpdateCode = 1001
        static let canceledCodes: Set<Int> = [4007, 4008]

        init(error: (any Error)?) {
            guard let error else {
                self = .finished
                return
            }
            let ns = error as NSError
            if ns.domain == "SUSparkleErrorDomain", ns.code == Self.noUpdateCode {
                self = .noUpdate
            } else if ns.domain == "SUSparkleErrorDomain", Self.canceledCodes.contains(ns.code) {
                self = .canceled
            } else {
                self = .failed
            }
        }
    }

    var isAvailable: Bool
    var isChecking = false
    var result: Result = .none
    var lastChecked: Date?

    static let unavailableText = "Updates are only available in release builds."

    mutating func finishCycle(_ outcome: CycleOutcome, lastChecked: Date) {
        isChecking = false
        self.lastChecked = lastChecked
        switch outcome {
        case .noUpdate: result = .upToDate
        case .failed: result = .failed
        case .finished, .canceled: break
        }
    }

    func text(now: Date = Date()) -> String {
        guard isAvailable else { return Self.unavailableText }
        if isChecking { return "Checking…" }
        let checked = lastChecked.map { "Last checked \(Self.relative($0, now: now))." }
        switch result {
        case .available(let version):
            return version.isEmpty ? "A new version of Almanac is available." : "Almanac \(version) is available."
        case .failed:
            return "Couldn't check for updates. Try again later."
        case .upToDate:
            return ["You're up to date.", checked].compactMap { $0 }.joined(separator: " ")
        case .none:
            return checked ?? "Not checked yet."
        }
    }

    /// "just now", "5 minutes ago", "yesterday".
    static func relative(_ date: Date, now: Date) -> String {
        if abs(now.timeIntervalSince(date)) < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// "Check for Updates…" in the app menu, after About. Absent when updates are off.
struct UpdateCommands: Commands {
    @ObservedObject var updater: AppUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
        }
    }
}
