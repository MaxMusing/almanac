import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--screenshots") else { return }
        // Run after AppState exists via shared environment — defer slightly
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            // Find AppState from AlmanacApp via notification
            NotificationCenter.default.post(name: .almanacRunScreenshots, object: nil)
        }
    }
}

extension Notification.Name {
    static let almanacRunScreenshots = Notification.Name("almanacRunScreenshots")
}
