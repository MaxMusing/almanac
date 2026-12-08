import AppKit
import SwiftUI

@main
struct AlmanacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        // Settings, About and Acknowledgements are a dialog inside this window (SettingsDialog),
        // not windows of their own.
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .environmentObject(appState.chat)
                .environmentObject(appState.prefs)
                .environmentObject(appState.downloads)
                .environmentObject(appState.downloadActivity)
                .environmentObject(appState.library)
                .environmentObject(appState.browser)
                .environmentObject(appState.maps)
                .environmentObject(appState.updater)
                .frame(minWidth: 760, minHeight: 560)
                .modifier(MotionEnvironment())
                .onAppear { UITour.startIfRequested(app: appState) }
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            AppMenuCommands(app: appState, updater: appState.updater)
            AlmanacCommands(app: appState, chat: appState.chat)
            LibraryCommands(
                app: appState, chat: appState.chat, browser: appState.browser, page: appState.browser.page, maps: appState.maps)
        }
    }
}

/// The app menu and Help menu. About and Check for Updates… share one group: a separate
/// `CommandGroup(after: .appInfo)` next to one replacing `.appInfo` can go missing from the menu.
/// Check for Updates… is always there, disabled in builds without updates (Debug, forks).
struct AppMenuCommands: Commands {
    @ObservedObject var app: AppState
    @ObservedObject var updater: AppUpdater

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Almanac") { app.openSettings(.about) }
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { app.openSettings() }
                .keyboardShortcut(",", modifiers: [.command])
        }
        CommandGroup(replacing: .help) {
            Button("Acknowledgements") { app.openAcknowledgements() }
            Button("Almanac on GitHub") { NSWorkspace.shared.open(AboutAlmanac.sourceURL) }
        }
    }
}

/// Menu commands snap: shortcuts are repeated all day, and motion makes them feel delayed.
/// While the Settings dialog is open the ones that act on the window behind it are disabled.
struct AlmanacCommands: Commands {
    @ObservedObject var app: AppState
    @ObservedObject var chat: ChatController

    private var blocked: Bool { app.settings.isOpen }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { DS.Motion.snap { chat.newChat() } }
                .keyboardShortcut("n", modifiers: [.command])
                .disabled(blocked)
        }
        CommandGroup(before: .sidebar) {
            Button("Search Chats") { DS.Motion.snap { chat.showThreadSearch = true } }
                .keyboardShortcut("k", modifiers: [.command])
                .disabled(blocked)
            Button(chat.readerVisible ? "Hide Reader" : "Show Reader") { chat.toggleReader() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(blocked)
            Divider()
        }
        CommandMenu("Chat") {
            Button("Stop Answering") { DS.Motion.snap { chat.stop() } }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(!chat.isGenerating)
            Button("Regenerate") { DS.Motion.snap { chat.regenerate() } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(blocked || chat.isGenerating || chat.messages.last?.role != .assistant)
            Button("Copy Last Answer") { DS.Motion.snap { chat.copyLastAnswer() } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(chat.messages.last?.role != .assistant)
            Divider()
            Button("Focus Message Box") { chat.composerFocusToken += 1 }
                .keyboardShortcut("l", modifiers: [.command])
                .disabled(blocked)
        }
    }
}
