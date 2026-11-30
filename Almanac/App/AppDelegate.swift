import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The first tooltip waits long enough to avoid accidents; AppKit then shows
        // neighbouring ones immediately while one is up.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 500])
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
