import SwiftUI
import WebKit

/// A full-width article: contents on the left when the window is wide enough, find bar on ⌘F,
/// and the Ask pill at the bottom.
struct LibraryArticleView: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var chat: ChatController
    @ObservedObject var page: ArticlePageController
    /// False while another Library screen is showing over it.
    var active = true
    @AppStorage("library.showContents") private var showContents = true
    @Environment(\.motionReduced) private var reduced

    /// Wide enough for a contents column beside a 700 pt article.
    static let contentsMinWidth: CGFloat = 1020

    var body: some View {
        GeometryReader { geo in
            let contents = showContents && !page.failed && page.outline.count >= 3 && geo.size.width >= Self.contentsMinWidth
            HStack(spacing: 0) {
                if contents {
                    ArticleContentsColumn(page: page)
                        .frame(width: 232)
                        .transition(.opacity)
                }
                ZStack(alignment: .bottom) {
                    ArticlePageWebView(page: page, active: active)
                        .opacity(page.readyRef == page.ref && !page.failed ? 1 : 0)
                        .animation(DS.Motion.reveal, value: page.readyRef)
                    if page.failed {
                        failure
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if page.readyRef != nil, !page.failed, let ref = page.ref {
                        AskAboutArticleButton {
                            chat.askAbout(ArticleRef(archiveID: ref.archiveID, path: ref.path, title: page.title ?? ref.title))
                        }
                        .padding(.bottom, 20)
                        .tourAnchor("library-ask")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    if page.findVisible {
                        FindInArticleBar(page: page)
                            .padding(.top, 10)
                            .padding(.trailing, 16)
                            .transition(.nudge(y: -6, reduced: reduced))
                    }
                }
            }
        }
    }

    private var failure: some View {
        VStack(spacing: 6) {
            if page.problem == .stalled {
                Text("This page didn't open")
                    .font(DS.Font.headline)
                    .foregroundStyle(DS.Color.textPrimary)
                Button("Try Again") { page.retry() }
                    .buttonStyle(SecondaryButtonStyle())
                    .padding(.top, 8)
            } else {
                Text("This page isn't in your Library")
                    .font(DS.Font.headline)
                    .foregroundStyle(DS.Color.textPrimary)
                Text("It may be in a collection that isn't downloaded.")
                    .font(DS.Font.ui)
                    .foregroundStyle(DS.Color.textSecondary)
            }
        }
    }
}

/// Hosts the page controller's long-lived web view. It stays in the window while other Library
/// screens are on top, so it's never re-parented and keeps drawing, and articles open at once.
private struct ArticlePageWebView: NSViewRepresentable {
    let page: ArticlePageController
    let active: Bool

    func makeNSView(context: Context) -> WKWebView { page.webView }

    func updateNSView(_ webView: WKWebView, context: Context) {
        // Keys typed on other screens shouldn't scroll the hidden article.
        guard !active, let window = webView.window, let responder = window.firstResponder as? NSView,
            responder.isDescendant(of: webView)
        else { return }
        window.makeFirstResponder(nil)
    }
}

// MARK: - Contents

private struct ArticleContentsColumn: View {
    @ObservedObject var page: ArticlePageController

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    SectionHeader(title: "Contents")
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                    row(id: nil, text: "(Top)", level: 2)
                    ForEach(page.outline) { heading in
                        row(id: heading.id, text: heading.text, level: heading.level)
                            .id(heading.id)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .padding(.top, 28)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.never)
            .onChange(of: page.currentSection) {
                if let id = page.currentSection { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .tourAnchor("library-contents")
    }

    private func row(id: String?, text: String, level: Int) -> some View {
        let current = page.currentSection == id
        return Button {
            if let id, let heading = page.outline.first(where: { $0.id == id }) {
                page.scrollTo(heading)
            } else {
                page.webView.evaluateJavaScript("window.scrollTo(0, 0);")
            }
        } label: {
            Text(text)
                .font(current ? DS.Font.uiMedium : DS.Font.ui)
                .foregroundStyle(current ? DS.Color.textPrimary : DS.Color.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .padding(.leading, level > 2 ? 22 : 10)
                .padding(.trailing, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
    }
}

/// The toolbar's Contents menu, for windows too narrow for the column.
struct ArticleContentsMenu: View {
    @ObservedObject var page: ArticlePageController
    @AppStorage("library.showContents") private var showContents = true

    var body: some View {
        Menu {
            Toggle("Show Contents Beside Article", isOn: $showContents)
            Divider()
            ForEach(page.outline) { heading in
                Button((heading.level > 2 ? "    " : "") + heading.text) { page.scrollTo(heading) }
            }
        } label: {
            Image(icon: .listBullets)
        }
        .menuIndicator(.hidden)
        .help("Contents")
        .disabled(page.outline.isEmpty)
    }
}

// MARK: - Find

struct FindInArticleBar: View {
    @ObservedObject var page: ArticlePageController
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Icon(.magnifyingGlass, size: DS.IconSize.xs, weight: .bold)
                .foregroundStyle(DS.Color.textTertiary)
            TextField("Find in article", text: $text)
                .textFieldStyle(.plain)
                .font(DS.Font.ui)
                .frame(width: 170)
                .focused($focused)
                .onSubmit { page.findNext() }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    page.findPrevious()
                    return .handled
                }
                .onExitCommand { page.closeFind() }
                .onChange(of: text) { page.find(text) }
            Text(countLabel)
                .font(DS.Font.caption.monospacedDigit())
                .foregroundStyle(DS.Color.textTertiary)
                .frame(minWidth: 52, alignment: .trailing)
            IconButton(icon: .caretUp, help: "Previous (⇧⌘G)", size: 24, iconSize: DS.IconSize.s) {
                page.findPrevious()
            }
            .disabled(page.findCount == 0)
            IconButton(icon: .caretDown, help: "Next (⌘G)", size: 24, iconSize: DS.IconSize.s) {
                page.findNext()
            }
            .disabled(page.findCount == 0)
            IconButton(icon: .x, help: "Done", size: 24, iconSize: DS.IconSize.s) {
                page.closeFind()
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 36)
        .background(Capsule(style: .continuous).fill(DS.Color.composer))
        .overlay(Capsule(style: .continuous).strokeBorder(DS.Color.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        .onAppear {
            text = page.findQuery
            focused = true
        }
        .onChange(of: page.findFocusToken) { focused = true }
        .tourAnchor("library-find")
    }

    private var countLabel: String {
        if text.isEmpty { return "" }
        if page.findCount == 0 { return "No matches" }
        return "\(page.findIndex + 1) of \(page.findCount)"
    }
}
