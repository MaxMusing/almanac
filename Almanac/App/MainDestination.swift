import Foundation

/// The page beside the sidebar: a conversation, the full-page Library or the Map.
enum MainDestination: Equatable, Sendable {
    case chat
    case library
    case map

    /// Back, Forward and Library Home act on the Library's own history, and only while it shows.
    /// The Map and the conversation have none.
    var usesLibraryHistory: Bool { self == .library }
}

/// Which page the window shows and what moves it. Launch always starts on the conversation; the
/// Library keeps its own history (`LibraryBrowser`) while other pages show, so going back to it
/// lands where it was. Pure, so the rules are tested without a window; `ChatController` holds one.
struct MainNavigation: Equatable, Sendable {
    private(set) var destination: MainDestination = .chat

    /// The sidebar's Library and Map rows, their menu commands, and links between the pages.
    mutating func show(_ page: MainDestination) {
        destination = page
    }

    /// A thread picked in the sidebar or Search chats, a new chat, or a question about an article
    /// (which starts a new chat): always back to the conversation.
    mutating func showChat() {
        destination = .chat
    }
}

/// What ⌘F does on the page showing: find in the article being read, or search the map.
enum FindCommand: Equatable, Sendable {
    case findInArticle
    case searchMap

    var title: String {
        switch self {
        case .findInArticle: "Find in Article…"
        case .searchMap: "Search Map"
        }
    }

    /// Nil when ⌘F has nothing to do here (the conversation, Library home, a map with no packs),
    /// so the key goes to whatever has focus as before.
    static func on(_ destination: MainDestination, readingArticle: Bool, mapHasPacks: Bool) -> FindCommand? {
        switch destination {
        case .library: readingArticle ? .findInArticle : nil
        case .map: mapHasPacks ? .searchMap : nil
        case .chat: nil
        }
    }
}
