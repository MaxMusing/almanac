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
                .frame(minWidth: 760, minHeight: 560)
                .onAppear { UITour.startIfRequested(app: appState) }
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { AlmanacCommands(chat: appState.chat) }

        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(appState.prefs)
                .environmentObject(appState.downloads)
                .environmentObject(appState.library)
                .environmentObject(appState.chat)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

struct AlmanacCommands: Commands {
    @ObservedObject var chat: ChatController

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") { chat.newChat() }
                .keyboardShortcut("n", modifiers: [.command])
        }
        CommandGroup(before: .sidebar) {
            Button("Search Chats") { chat.showThreadSearch = true }
                .keyboardShortcut("k", modifiers: [.command])
            Button("Library") { chat.openLibrary() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button(chat.readerVisible ? "Hide Reader" : "Show Reader") { chat.readerVisible.toggle() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Divider()
        }
        CommandMenu("Chat") {
            Button("Stop Answering") { chat.stop() }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(!chat.isGenerating)
            Button("Regenerate") { chat.regenerate() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(chat.isGenerating || chat.messages.last?.role != .assistant)
            Button("Copy Last Answer") { chat.copyLastAnswer() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(chat.messages.last?.role != .assistant)
            Divider()
            Button("Focus Composer") { chat.composerFocusToken += 1 }
                .keyboardShortcut("l", modifiers: [.command])
        }
    }
}
