import SwiftUI
import WebKit

/// The column itself snaps open (see `ChatController.presentReader`); on a click the content
/// slides in from the trailing edge, transform and opacity only.
struct ReaderPanel: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var library: LibraryService
    @Environment(\.motionReduced) private var reduced
    @StateObject private var web = ReaderWebState()
    @State private var entered: Bool

    init(enters: Bool) {
        _entered = State(initialValue: !enters)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            ZStack(alignment: .bottom) {
                if let c = chat.readerCitation, MyFilesIndex.owns(c.archiveID) {
                    MyFileReaderView(path: c.path, snippet: c.snippet)
                        .id(c.id)
                        .accessibilityLabel(c.title)
                    askButton
                        .padding(.bottom, 18)
                } else if let c = chat.readerCitation {
                    ZimWebView(citation: c, state: web)
                        .id(c.id)
                        .accessibilityLabel(web.title ?? c.title)
                        // Revealed once styled, scrolled to the cited passage and drawn there.
                        // Only the opacity animates, and only on the way in.
                        .animation(web.readyID == c.id ? DS.Motion.reveal : nil) {
                            $0.opacity(web.readyID == c.id ? 1 : 0)
                        }
                    askButton
                        .padding(.bottom, 18)
                } else {
                    LibraryBrowseView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .opacity(entered ? 1 : 0)
        .offset(x: entered || reduced ? 0 : 8)
        .background(DS.Color.surface)
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            guard !entered else { return }
            withAnimation(DS.Motion.enter) { entered = true }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 4) {
            if chat.readerCitation != nil {
                IconButton(icon: .caretLeft, help: web.canGoBack && !showsOwnFile ? "Back" : "Library") {
                    if web.canGoBack && !showsOwnFile { web.goBack() } else { chat.readerCitation = nil }
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.readerCitation.map { showsOwnFile ? $0.title : web.title ?? $0.title } ?? "Library")
                    .font(DS.Font.headline)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Icon(.wifiSlash, size: DS.IconSize.xs, weight: .bold)
                    sourceLine
                }
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.textTertiary)
                .lineLimit(1)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(spokenSourceLine)
            }
            .padding(.leading, chat.readerCitation == nil ? 8 : 2)
            Spacer(minLength: 8)
            IconButton(icon: .x, help: "Close") {
                chat.closeReader()
            }
            .tourAnchor("reader-close")
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
    }

    /// The citation is one of the user's own files, which the web view never shows.
    private var showsOwnFile: Bool {
        chat.readerCitation.map { MyFilesIndex.owns($0.archiveID) } ?? false
    }

    private var libraryLine: String {
        library.openItems.isEmpty ? "Nothing downloaded yet" : "\(library.openItems.count) on this Mac · Offline"
    }

    /// "Wikipedia · Oct 2026 · Offline". An old edition reads "Edition from Mar 2024", a shade
    /// brighter than the rest of the line, and nothing louder.
    private var sourceLine: Text {
        guard let c = chat.readerCitation else { return Text(libraryLine) }
        let source = library.citationSource(archiveID: c.archiveID, path: c.path)
        guard let hint = source.ageHint() else { return Text("\(source.label) · Offline") }
        return Text("\(source.name) · \(Text(hint).foregroundStyle(DS.Color.textSecondary)) · Offline")
    }

    /// "Source: Wikipedia, edition Oct 2026, offline".
    private var spokenSourceLine: String {
        guard let c = chat.readerCitation else { return libraryLine }
        return "\(library.citationSource(archiveID: c.archiveID, path: c.path).spokenLabel()), offline"
    }

    private var askButton: some View {
        AskAboutArticleButton {
            guard let c = chat.readerCitation else { return }
            // Links inside the reader move away from the cited article; ask about the page on screen.
            let shown = showsOwnFile ? nil : web.webView?.url.flatMap(ArticleRenderer.article(from:))
            chat.attach(
                ArticleRef(
                    archiveID: shown?.archiveID ?? c.archiveID, path: shown?.path ?? c.path,
                    title: web.title ?? c.title))
        }
    }
}

struct LibraryBrowseView: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var library: LibraryService
    @State private var query = ""
    @State private var hits: [LibrarySearchHit] = []
    /// The query `hits` belong to, so "No articles match" never flashes mid-typing.
    @State private var searched = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Icon(.magnifyingGlass, size: DS.IconSize.m)
                    .foregroundStyle(DS.Color.textTertiary)
                TextField("Search your Library", text: $query)
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .font(DS.Font.callout)
                    .focused($focused)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Icon(.xCircle, size: DS.IconSize.m, weight: .fill).foregroundStyle(DS.Color.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: DS.Radius.rowLarge, style: .continuous).fill(DS.Color.bubble))
            .padding(12)

            if query.isEmpty {
                libraryOverview
            } else if hits.isEmpty && searched == query {
                emptyResult
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(hits) { hit in
                            Button {
                                open(hit)
                            } label: {
                                resultRow(hit)
                            }
                            .buttonStyle(RowButtonStyle(radius: DS.Radius.rowLarge))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                }
            }
        }
        .onAppear { focused = true }
        // Full-text search across the Library takes a moment, so it waits for a pause in typing
        // and runs off the main thread.
        .task(id: query) {
            guard !query.isEmpty else {
                hits = []
                searched = ""
                return
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let q = query
            let found = await library.reader.searchInBackground(q, limit: 30)
            guard !Task.isCancelled else { return }
            hits = found
            searched = q
        }
    }

    private func resultRow(_ hit: LibrarySearchHit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(hit.title)
                .font(DS.Font.calloutMedium)
                .foregroundStyle(DS.Color.textPrimary)
                .lineLimit(1)
            if let snippet = hit.snippet, !snippet.isEmpty {
                Text(snippet.replacingOccurrences(of: "\n", with: " "))
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textSecondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private var libraryOverview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SectionHeader(title: "On this Mac")
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                if library.openItems.isEmpty {
                    Text("Your Library is empty. Add Wikipedia and more in Settings.")
                        .font(DS.Font.callout)
                        .foregroundStyle(DS.Color.textSecondary)
                        .padding(12)
                }
                ForEach(library.openItems, id: \.id) { item in
                    Button {
                        if let main = library.mainPage(archiveID: item.id) {
                            chat.openCitation(
                                Citation(
                                    id: UUID().uuidString, index: 0, title: library.displayName(archiveID: item.id), path: main, archiveID: item.id,
                                    snippet: nil))
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Icon(.book, size: DS.IconSize.l)
                                .foregroundStyle(DS.Color.textSecondary)
                                .frame(width: 32, height: 32)
                                .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).fill(DS.Color.bubble))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(library.displayName(archiveID: item.id))
                                    .font(DS.Font.calloutMedium)
                                    .foregroundStyle(DS.Color.textPrimary)
                                    .lineLimit(1)
                                Text(library.edition(archiveID: item.id))
                                    .font(DS.Font.caption)
                                    .foregroundStyle(DS.Color.textTertiary)
                            }
                            Spacer()
                            Icon(.caretRight, size: DS.IconSize.s, weight: .bold)
                                .foregroundStyle(DS.Color.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle(radius: DS.Radius.rowLarge))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            MyFilesOverview()
                .padding(.horizontal, 8)
                .padding(.top, 14)
        }
    }

    private var emptyResult: some View {
        VStack(spacing: 6) {
            Spacer()
            Text("No articles match “\(query)”")
                .font(DS.Font.calloutMedium)
                .foregroundStyle(DS.Color.textPrimary)
            Text("Try fewer or different words.")
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.textSecondary)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func open(_ hit: LibrarySearchHit) {
        chat.openCitation(
            Citation(
                id: UUID().uuidString, index: 0, title: hit.title, path: hit.path,
                archiveID: hit.archiveID, snippet: nil))
    }
}

// MARK: - Web view

@MainActor
final class ReaderWebState: ObservableObject {
    @Published var title: String?
    @Published var canGoBack = false
    /// The citation whose page has loaded, been styled and scrolled to its passage.
    @Published var readyID: String?
    weak var webView: WKWebView?

    func goBack() { webView?.goBack() }
}

struct ZimWebView: NSViewRepresentable {
    let citation: Citation
    @ObservedObject var state: ReaderWebState

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeNSView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let wv = ArticleRenderer.makeWebView(mode: .inspector, messageHandler: WeakScriptHandler(coordinator))
        wv.navigationDelegate = coordinator
        wv.allowsBackForwardNavigationGestures = true
        coordinator.snippet = citation.snippet
        coordinator.articleTitle = citation.title
        coordinator.citationID = citation.id
        state.webView = wv
        state.title = nil
        state.canGoBack = false
        coordinator.open(archiveID: citation.archiveID, path: citation.path, in: wv)
        return wv
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    private static var warmer: WKWebView?

    /// Starts WebKit's helper processes ahead of time, so the first citation doesn't stall
    /// the main thread while they launch.
    static func prewarm() {
        guard warmer == nil else { return }
        // The same data store as the article web views, so it warms the session they use.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = ArticleRenderer.dataStore
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.loadHTMLString("<html></html>", baseURL: nil)
        warmer = wv
    }

    /// Shows the cited article once its text and styles are in, with the cited passage
    /// highlighted. Loads it again if the web content process dies, so the reader never stays blank.
    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let state: ReaderWebState
        var snippet: String?
        var articleTitle: String?
        var citationID: String?
        /// The article the latest load is for, and whether it has been shown.
        private var article: (archiveID: String, path: String)?
        private var shownURL: URL?
        private var cited: (archiveID: String, path: String)?
        /// The cited passage, to highlight again if the page has to be reloaded.
        private var lastSnippet: String?
        private var reloads = 0

        init(state: ReaderWebState) { self.state = state }

        func open(archiveID: String, path: String, in webView: WKWebView) {
            guard let url = ZimSchemeHandler.url(archiveID: archiveID, path: path) else { return }
            cited = cited ?? (archiveID, path)
            article = (archiveID, path)
            shownURL = nil
            ArticleLoadMonitor.shared.began(.reader, archiveID: archiveID, path: path)
            OfflineContentRules.whenReady(
                load: { [weak self, weak webView] in
                    guard let self, let webView, self.article?.archiveID == archiveID, self.article?.path == path else { return }
                    webView.load(URLRequest(url: url))
                },
                // Like a failed load: show what's there rather than wait forever.
                blocked: { [weak self] in self?.reveal() })
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], body["type"] as? String == "ready",
                let webView = message.webView
            else { return }
            show(webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            state.title = (webView.title?.isEmpty == false) ? webView.title : nil
            state.canGoBack = webView.canGoBack
            show(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if !ArticlePageController.isCancellation(error) { reveal() }
        }

        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            if !ArticlePageController.isCancellation(error) { reveal() }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ArticleLoadMonitor.shared.webContentTerminated(.reader)
            guard reloads < 3, let shown = (webView.url ?? shownURL).flatMap(ArticleRenderer.article(from:)) else { return }
            reloads += 1
            if let cited, cited == shown { snippet = lastSnippet }
            open(archiveID: shown.archiveID, path: shown.path, in: webView)
        }

        /// Highlights the cited passage (first time on the cited article) and shows the page.
        private func show(_ webView: WKWebView) {
            guard let url = webView.url, shownURL != url else { return }
            shownURL = url
            state.title = (webView.title?.isEmpty == false) ? webView.title : state.title
            let query = (snippet ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if snippet != nil { lastSnippet = snippet }
            snippet = nil
            var js = "window.almanacHighlight && window.almanacHighlight(\(Self.jsString(query)), \(Self.jsString(articleTitle ?? "")));"
            if let shown = ArticleRenderer.article(from: url) {
                js += LibraryService.shared.attribution(archiveID: shown.archiveID).script
            }
            Task { [weak self] in
                _ = await webView.evaluateString(js, timeout: .seconds(2))
                // The jump to the passage is drawn before the page shows, so it never moves on screen.
                await webView.nextFrames(timeout: .milliseconds(100))
                guard let self, self.shownURL == url else { return }
                self.reveal()
            }
        }

        private func reveal() {
            if state.readyID != citationID { state.readyID = citationID }
            if let article {
                ArticleLoadMonitor.shared.ended(.reader, archiveID: article.archiveID, path: article.path, outcome: .shown)
            }
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(ExternalNavigationPolicy.allows(action) ? .allow : .cancel)
        }

        static func jsString(_ s: String) -> String { ArticleRenderer.jsString(s) }
    }
}
