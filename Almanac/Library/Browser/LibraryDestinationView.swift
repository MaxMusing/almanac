import SwiftUI

/// The full-page Library: one destination with its own back and forward history.
struct LibraryDestinationView: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var maps: MapLibrary
    let showsNewChat: Bool

    var body: some View {
        ZStack {
            DS.Color.surface
            LibraryArticleView(page: browser.page, active: isArticle)
                .opacity(isArticle ? 1 : 0)
                .allowsHitTesting(isArticle)
                .accessibilityHidden(!isArticle)
            if !isArticle {
                screen
            }
        }
        .toolbar { toolbar }
        .navigationTitle(title)
        .toolbarBackground(.hidden, for: .windowToolbar)
    }

    private var isArticle: Bool {
        if case .article = browser.route { return true }
        return false
    }

    /// Every screen but the article, which stays mounted underneath.
    @ViewBuilder private var screen: some View {
        switch browser.route {
        case .home:
            LibraryHomeView()
        case .search:
            LibrarySearchResultsView(search: browser.results)
        case .article:
            EmptyView()
        case .map:
            MapScreen(map: maps.controller)
        }
    }

    private var title: String {
        switch browser.route {
        case .home, .search: "Library"
        case .article(let ref): browser.page.title ?? ref.title
        case .map: "Map"
        }
    }

    /// On macOS 26 the window toolbar draws each item as Liquid Glass: New chat and Home get
    /// their own circles, and Back and Forward share one capsule with a divider between them.
    /// Fixed spacers keep those shapes apart; earlier systems show the same plain buttons.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if showsNewChat {
            ToolbarItem(placement: .navigation) {
                Button {
                    chat.newChat()
                } label: {
                    Image(icon: .notePencil)
                }
                .help("New chat (⌘N)")
                .accessibilityLabel("New chat")
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .navigation)
            }
        }
        ToolbarItem(placement: .navigation) {
            Button {
                browser.open(.home)
            } label: {
                Image(icon: .home)
            }
            .help("Library home (⇧⌘H)")
            .accessibilityLabel("Home")
            .disabled(browser.route == .home)
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .navigation)
        }
        ToolbarItemGroup(placement: .navigation) {
            Button {
                browser.back()
            } label: {
                Image(icon: .caretLeft)
                    .fontWeight(.medium)
            }
            .help("Back (⌘[)")
            .accessibilityLabel("Back")
            .disabled(!browser.canGoBack)
            Button {
                browser.forward()
            } label: {
                Image(icon: .caretRight)
                    .fontWeight(.medium)
            }
            .help("Forward (⌘])")
            .accessibilityLabel("Forward")
            .disabled(!browser.canGoForward)
        }
        ToolbarItem(placement: .principal) {
            LibrarySearchField()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if case .article = browser.route {
                Button {
                    DS.Motion.snap { browser.page.showFind() }
                } label: {
                    Image(icon: .magnifyingGlass)
                }
                .help("Find in article (⌘F)")
            }
        }
    }
}

/// The toolbar search field: typing searches every collection; arrows pick a result and
/// Return opens it.
private struct LibrarySearchField: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var maps: MapLibrary
    @FocusState private var focused: Bool
    @State private var text = ""

    /// On the Map screen the field searches places instead of articles.
    private var onMap: Bool { browser.route == .map && maps.hasPacks }

    var body: some View {
        HStack(spacing: 6) {
            Icon(.magnifyingGlass, size: DS.IconSize.xs, weight: .bold)
                .foregroundStyle(DS.Color.textTertiary)
            TextField(onMap ? "Search places" : "Search the Library", text: $text)
                .textFieldStyle(.plain)
                .font(DS.Font.ui)
                .focused($focused)
                .onSubmit {
                    if onMap { maps.controller.chooseResult() } else { browser.openSelectedResult() }
                }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onExitCommand {
                    if !text.isEmpty { text = "" } else { focused = false }
                }
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Icon(.xCircle, size: DS.IconSize.s, weight: .fill)
                        .foregroundStyle(DS.Color.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 340, height: 28)
        .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).fill(DS.Color.hover))
        .onChange(of: text) {
            if onMap {
                maps.controller.search(text)
            } else if text != browser.query {
                browser.search(text)
            }
        }
        .onChange(of: browser.query) { if !onMap, text != browser.query { text = browser.query } }
        .onChange(of: onMap) {
            text = onMap ? maps.controller.query : browser.query
            if !onMap { maps.controller.clearSearch() }
        }
        .onChange(of: browser.searchFocusToken) { focused = true }
        .onAppear {
            text = onMap ? maps.controller.query : browser.query
            if browser.searchFocusToken > 0, browser.route == .home { focused = true }
        }
        .tourAnchor("library-search")
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        if onMap {
            guard !maps.controller.results.isEmpty else { return .ignored }
            maps.controller.moveResult(delta)
            return .handled
        }
        guard case .search = browser.route else { return .ignored }
        browser.results.move(delta)
        return .handled
    }
}
