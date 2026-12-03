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
        case .myFile(let ref):
            MyFileReaderView(path: ref.path)
        case .map:
            MapScreen(map: maps.controller)
        }
    }

    private var title: String {
        switch browser.route {
        case .home, .search: "Library"
        case .article(let ref): browser.page.title ?? ref.title
        case .myFile(let ref): ref.title
        case .map: "Map"
        }
    }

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
        }
        // The system would wrap Home, Back and Forward in one shared capsule; they draw
        // their own glass instead.
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .navigation) {
                LibraryNavControls()
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) {
                LibraryNavControls()
            }
        }
        // The field draws its own single capsule; the system's toolbar glass around it would make
        // a box within a box.
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) {
                LibrarySearchField()
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) {
                LibrarySearchField()
            }
        }
        // Always there, invisible off an article, so the toolbar never shifts as articles open.
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .primaryAction) {
                findButton
            }
            .sharedBackgroundVisibility(isArticle ? .automatic : .hidden)
        } else {
            ToolbarItem(placement: .primaryAction) {
                findButton
            }
        }
    }
}

extension LibraryDestinationView {
    fileprivate var findButton: some View {
        Button {
            DS.Motion.snap { browser.page.showFind() }
        } label: {
            Image(icon: .findInText)
        }
        .help("Find in article (⌘F)")
        .accessibilityLabel("Find in article")
        .disabled(!isArticle)
        .opacity(isArticle ? 1 : 0)
        .allowsHitTesting(isArticle)
        .accessibilityHidden(!isArticle)
    }
}

/// Home in a glass circle, then Back and Forward sharing a glass capsule split by a hairline,
/// sized like the system toolbar buttons beside them.
private struct LibraryNavControls: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @Environment(\.displayScale) private var displayScale

    static let height: CGFloat = 36

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    home
                        .glassEffect(.regular.interactive(), in: .circle)
                    arrows
                        .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
        } else {
            HStack(spacing: 8) {
                home
                    .background(Circle().fill(.regularMaterial))
                    .overlay(Circle().strokeBorder(DS.Color.border, lineWidth: 1 / displayScale))
                arrows
                    .background(Capsule(style: .continuous).fill(.regularMaterial))
                    .overlay(Capsule(style: .continuous).strokeBorder(DS.Color.border, lineWidth: 1 / displayScale))
            }
        }
    }

    private var home: some View {
        LibraryNavButton(icon: .home, label: "Home", help: "Library home (⇧⌘H)", width: Self.height) {
            browser.open(.home)
        }
        .disabled(browser.route == .home)
    }

    private var arrows: some View {
        HStack(spacing: 0) {
            LibraryNavButton(icon: .caretLeft, label: "Back", help: "Back (⌘[)", width: 40) {
                browser.back()
            }
            .disabled(!browser.canGoBack)
            Rectangle()
                .fill(DS.Color.border)
                .frame(width: 1 / displayScale, height: 17)
                .accessibilityHidden(true)
            LibraryNavButton(icon: .caretRight, label: "Forward", help: "Forward (⌘])", width: 40) {
                browser.forward()
            }
            .disabled(!browser.canGoForward)
        }
    }
}

private struct LibraryNavButton: View {
    let icon: Icon.Name
    let label: String
    let help: String
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(icon: icon)
                .font(.system(size: 15, weight: .medium))
                .frame(width: width, height: LibraryNavControls.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(LibraryNavButtonStyle())
        .help(help)
        .accessibilityLabel(label)
    }
}

/// Primary-colored symbol that dips while pressed and dims when disabled.
private struct LibraryNavButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.motionReduced) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(DS.Color.textPrimary)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .scaleEffect(configuration.isPressed && !reduced ? DS.Motion.iconPressScale : 1)
            .animation(DS.Motion.press, value: configuration.isPressed)
            .allowsHitTesting(isEnabled)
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
        HStack(spacing: 7) {
            Icon(.magnifyingGlass, size: DS.IconSize.s, weight: .regular)
                .foregroundStyle(DS.Color.textTertiary)
            TextField(onMap ? "Search places" : "Search the Library", text: $text)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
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
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, text.isEmpty ? 13 : 9)
        .frame(width: 340, height: LibraryNavControls.height)
        .modifier(ToolbarFieldChrome(focused: focused))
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

/// The toolbar search field's one container: a glass capsule like the navigation controls beside
/// it (material before macOS 26), with a slightly stronger edge while typing.
private struct ToolbarFieldChrome: ViewModifier {
    let focused: Bool
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
                .overlay(edge(resting: .clear))
        } else {
            content
                .background(Capsule(style: .continuous).fill(.regularMaterial))
                .overlay(edge(resting: DS.Color.border))
        }
    }

    private func edge(resting: Color) -> some View {
        Capsule(style: .continuous)
            .strokeBorder(focused ? DS.Color.borderHeavy : resting, lineWidth: 1 / displayScale)
            .animation(DS.Motion.hover, value: focused)
            .allowsHitTesting(false)
    }
}
