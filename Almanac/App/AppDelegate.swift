import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The first tooltip waits long enough to avoid accidents; AppKit then shows
        // neighbouring ones immediately while one is up.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 500])
        // Ready before the first Library page or map opens.
        MainActor.assumeIsolated { OfflineContentRules.prepare() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        // How far each download got, for the "Paused · 12.3 GB of 52.7 GB" shown on the next launch.
        DownloadManager.shared.saveProgress()
    }
}
