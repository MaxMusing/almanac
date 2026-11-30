import Combine
import Sparkle
import SwiftUI

/// App updates through Sparkle, for release builds only.
///
/// Debug builds and builds without an update key (`make build`, forks) never start the updater,
/// so they make no network requests and show no update menu item. Release builds check for updates
/// in the background once a day (`SUEnableAutomaticChecks` in Info.plist; Settings turns it off),
/// and nothing is installed without the user.
@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    @Published private var checksAutomatically = false
    private let controller: SPUStandardUpdaterController?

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
        guard Self.updatesEnabled(in: bundle) else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .removeDuplicates()
            .assign(to: &$checksAutomatically)
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    nonisolated static func updatesEnabled(in bundle: Bundle) -> Bool {
        #if DEBUG
            return false
        #else
            let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
            return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        #endif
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
