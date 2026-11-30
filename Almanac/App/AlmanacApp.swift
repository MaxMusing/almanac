import SwiftUI

@main
struct AlmanacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .environmentObject(appState.chat)
                .environmentObject(appState.prefs)
                .environmentObject(appState.downloads)
                .environmentObject(appState.library)
                .frame(minWidth: 980, minHeight: 640)
                .onReceive(NotificationCenter.default.publisher(for: .almanacRunScreenshots)) { _ in
                    ScreenshotExport.runIfRequested(appState: appState)
                }
                .onAppear {
                    ScreenshotExport.runIfRequested(appState: appState)
                    UITour.startIfRequested(app: appState)
                }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") {
                    appState.chat.newChat()
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            CommandGroup(after: .textEditing) {
                Button("Search Chats") {
                    appState.chat.showThreadSearch = true
                }
                .keyboardShortcut("k", modifiers: [.command])
                Button("Browse Library") {
                    appState.chat.readerVisible = true
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            }
            CommandGroup(after: .appSettings) {
                Button("Settings…") {
                    appState.showSettings = true
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(appState.prefs)
                .environmentObject(appState.downloads)
                .environmentObject(appState.library)
                .environmentObject(appState.chat)
        }
    }
}
