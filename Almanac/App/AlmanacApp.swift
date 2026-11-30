import SwiftUI

@main
struct AlmanacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()
    @StateObject private var updater = AppUpdater()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .environmentObject(appState.chat)
                .environmentObject(appState.prefs)
                .environmentObject(appState.downloads)
                .environmentObject(appState.library)
                .environmentObject(appState.browser)
                .environmentObject(appState.maps)
                .frame(minWidth: 760, minHeight: 560)
                .modifier(MotionEnvironment())
                .onAppear { UITour.startIfRequested(app: appState) }
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            AlmanacCommands(chat: appState.chat)
            LibraryCommands(chat: appState.chat, browser: appState.browser, page: appState.browser.page)
            UpdateCommands(updater: updater)
            AboutCommands()
        }

        Window("Acknowledgements", id: AboutAlmanac.windowID) {
            AcknowledgementsView()
                .modifier(MotionEnvironment())
        }
        .defaultSize(width: 680, height: 720)

        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(appState.prefs)
                .environmentObject(appState.downloads)
                .environmentObject(appState.library)
                .environmentObject(appState.chat)
                .environmentObject(appState.maps)
                .environmentObject(updater)
                .modifier(MotionEnvironment())
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

/// Menu commands snap: shortcuts are repeated all day, and motion makes them feel delayed.
struct AlmanacCommands: Commands {
    @ObservedObject var chat: ChatController

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { DS.Motion.snap { chat.newChat() } }
                .keyboardShortcut("n", modifiers: [.command])
        }
        CommandGroup(before: .sidebar) {
            Button("Search Chats") { DS.Motion.snap { chat.showThreadSearch = true } }
                .keyboardShortcut("k", modifiers: [.command])
            Button(chat.readerVisible ? "Hide Reader" : "Show Reader") { chat.toggleReader() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Divider()
        }
        CommandMenu("Chat") {
            Button("Stop Answering") { DS.Motion.snap { chat.stop() } }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(!chat.isGenerating)
            Button("Regenerate") { DS.Motion.snap { chat.regenerate() } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(chat.isGenerating || chat.messages.last?.role != .assistant)
            Button("Copy Last Answer") { DS.Motion.snap { chat.copyLastAnswer() } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(chat.messages.last?.role != .assistant)
            Divider()
            Button("Focus Composer") { chat.composerFocusToken += 1 }
                .keyboardShortcut("l", modifiers: [.command])
        }
    }
}
