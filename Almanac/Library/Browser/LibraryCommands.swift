import SwiftUI

/// Library menu commands. Like the rest of Almanac's shortcuts, they snap.
struct LibraryCommands: Commands {
    @ObservedObject var app: AppState
    @ObservedObject var chat: ChatController
    @ObservedObject var browser: LibraryBrowser
    @ObservedObject var page: ArticlePageController

    /// The Settings dialog is open over the window these act on.
    private var blocked: Bool { app.settings.isOpen }

    private var readingArticle: Bool {
        guard chat.libraryOpen, case .article = browser.route else { return false }
        return page.readyRef != nil
    }

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button("Library") {
                DS.Motion.snap { chat.libraryOpen = true }
                browser.focusSearch()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(blocked)
        }
        CommandGroup(after: .sidebar) {
            Divider()
            Button("Library Home") {
                DS.Motion.snap {
                    chat.libraryOpen = true
                    browser.open(.home)
                }
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(blocked || (chat.libraryOpen && browser.route == .home))
            Button("Back") { DS.Motion.snap { browser.back() } }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(blocked || !chat.libraryOpen || !browser.canGoBack)
            Button("Forward") { DS.Motion.snap { browser.forward() } }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(blocked || !chat.libraryOpen || !browser.canGoForward)
            Button("Random Article") {
                chat.libraryOpen = true
                browser.openRandom()
            }
            .disabled(blocked)
            Button("Map") {
                DS.Motion.snap {
                    chat.libraryOpen = true
                    browser.open(.map)
                }
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(blocked)
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Article…") { DS.Motion.snap { page.showFind() } }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(blocked || !readingArticle)
            Button("Find Next") { page.findNext() }
                .keyboardShortcut("g", modifiers: [.command])
                .disabled(blocked || !readingArticle || page.findCount == 0)
            Button("Find Previous") { page.findPrevious() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(blocked || !readingArticle || page.findCount == 0)
        }
    }
}
