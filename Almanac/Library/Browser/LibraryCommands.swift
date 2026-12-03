import SwiftUI

/// Library and Map menu commands. Like the rest of Almanac's shortcuts, they snap.
struct LibraryCommands: Commands {
    @ObservedObject var app: AppState
    @ObservedObject var chat: ChatController
    @ObservedObject var browser: LibraryBrowser
    @ObservedObject var page: ArticlePageController
    @ObservedObject var maps: MapLibrary

    /// The Settings dialog is open over the window these act on.
    private var blocked: Bool { app.settings.isOpen }

    private var readingArticle: Bool {
        guard chat.destination == .library, case .article = browser.route else { return false }
        return page.readyRef != nil
    }

    /// ⌘F: find in the article being read, or search the map.
    private var find: FindCommand? {
        FindCommand.on(chat.destination, readingArticle: readingArticle, mapHasPacks: maps.hasPacks)
    }

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button("Library") {
                DS.Motion.snap { chat.show(.library) }
                browser.focusSearch()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(blocked)
            Button("Map") { DS.Motion.snap { chat.show(.map) } }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(blocked)
        }
        CommandGroup(after: .sidebar) {
            Divider()
            Button("Library Home") {
                DS.Motion.snap {
                    chat.show(.library)
                    browser.open(.home)
                }
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(blocked || (chat.destination == .library && browser.route == .home))
            Button("Back") { DS.Motion.snap { browser.back() } }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(blocked || !chat.destination.usesLibraryHistory || !browser.canGoBack)
            Button("Forward") { DS.Motion.snap { browser.forward() } }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(blocked || !chat.destination.usesLibraryHistory || !browser.canGoForward)
            Button("Random Article") {
                chat.show(.library)
                browser.openRandom()
            }
            .disabled(blocked)
        }
        CommandGroup(after: .textEditing) {
            Button(find?.title ?? FindCommand.findInArticle.title) {
                switch find {
                case .findInArticle: DS.Motion.snap { page.showFind() }
                case .searchMap: maps.controller.focusSearch()
                case nil: break
                }
            }
            .keyboardShortcut("f", modifiers: [.command])
            .disabled(blocked || find == nil)
            Button("Find Next") { page.findNext() }
                .keyboardShortcut("g", modifiers: [.command])
                .disabled(blocked || !readingArticle || page.findCount == 0)
            Button("Find Previous") { page.findPrevious() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(blocked || !readingArticle || page.findCount == 0)
        }
    }
}
