import SwiftUI

/// Library menu commands. Like the rest of Almanac's shortcuts, they snap.
struct LibraryCommands: Commands {
    @ObservedObject var chat: ChatController
    @ObservedObject var browser: LibraryBrowser
    @ObservedObject var page: ArticlePageController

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
            .disabled(chat.libraryOpen && browser.route == .home)
            Button("Back") { DS.Motion.snap { browser.back() } }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(!chat.libraryOpen || !browser.canGoBack)
            Button("Forward") { DS.Motion.snap { browser.forward() } }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(!chat.libraryOpen || !browser.canGoForward)
            Button("Random Article") {
                chat.libraryOpen = true
                browser.openRandom()
            }
            Button("Map") {
                DS.Motion.snap {
                    chat.libraryOpen = true
                    browser.open(.map)
                }
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Article…") { DS.Motion.snap { page.showFind() } }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(!readingArticle)
            Button("Find Next") { page.findNext() }
                .keyboardShortcut("g", modifiers: [.command])
                .disabled(!readingArticle || page.findCount == 0)
            Button("Find Previous") { page.findPrevious() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!readingArticle || page.findCount == 0)
        }
    }
}
