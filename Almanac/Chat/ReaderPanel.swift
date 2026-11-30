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
                if let c = chat.readerCitation {
                    ZimWebView(citation: c, state: web)
                        .id(c.id)
                        // Revealed once styled and scrolled to the cited passage.
                        .opacity(web.readyID == c.id ? 1 : 0)
                        .animation(DS.Motion.reveal, value: web.readyID)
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
                IconButton(icon: .caretLeft, help: web.canGoBack ? "Back" : "Library") {
                    if web.canGoBack { web.goBack() } else { chat.readerCitation = nil }
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.readerCitation.map { web.title ?? $0.title } ?? "Library")
                    .font(DS.Font.headline)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Icon(.wifiSlash, size: DS.IconSize.xs, weight: .bold)
                    Text(sourceLine)
                }
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.textTertiary)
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

    private var sourceLine: String {
        guard let c = chat.readerCitation else {
            return library.openItems.isEmpty ? "Nothing downloaded yet" : "\(library.openItems.count) on this Mac · Offline"
        }
        return "\(library.displayName(archiveID: c.archiveID)) · Offline"
    }

    private var askButton: some View {
        AskAboutArticleButton {
            guard let c = chat.readerCitation else { return }
            // Links inside the reader move away from the cited article; ask about the page on screen.
            let shown = web.webView?.url.flatMap(ArticleRenderer.article(from:))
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
                    .font(DS.Font.callout)
                    .focused($focused)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Icon(.xCircle, size: DS.IconSize.m, weight: .fill).foregroundStyle(DS.Color.textTertiary)
                    }
                    .buttonStyle(.plain)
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
        // Full-text search takes 30–100 ms on the main thread, so it waits for a pause in typing.
        .task(id: query) {
            guard !query.isEmpty else {
                hits = []
                searched = ""
                return
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            hits = library.searchAttributed(query, limit: 30)
            searched = query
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
        let wv = ArticleRenderer.makeWebView(mode: .inspector)
        wv.navigationDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        context.coordinator.highlight = citation.snippet
        context.coordinator.articleTitle = citation.title
        context.coordinator.citationID = citation.id
        state.webView = wv
        state.title = nil
        state.canGoBack = false
        if let url = ZimSchemeHandler.url(archiveID: citation.archiveID, path: citation.path) {
            context.coordinator.article = (citation.archiveID, citation.path)
            ArticleLoadMonitor.shared.began(.reader, archiveID: citation.archiveID, path: citation.path)
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    private static var warmer: WKWebView?

    /// Starts WebKit's helper processes ahead of time, so the first citation doesn't stall
    /// the main thread while they launch.
    static func prewarm() {
        guard warmer == nil else { return }
        let wv = WKWebView(frame: .zero)
        wv.loadHTMLString("<html></html>", baseURL: nil)
        warmer = wv
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let state: ReaderWebState
        var highlight: String?
        var articleTitle: String?
        var citationID: String?
        var article: (archiveID: String, path: String)?

        init(state: ReaderWebState) { self.state = state }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let title = webView.title
            Task { @MainActor in
                self.state.title = (title?.isEmpty == false) ? title : nil
                self.state.canGoBack = webView.canGoBack
            }
            let query = (highlight ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            highlight = nil
            let js = "window.almanacHighlight && window.almanacHighlight(\(Self.jsString(query)), \(Self.jsString(articleTitle ?? "")));"
            webView.evaluateJavaScript(js) { [weak self] _, _ in self?.reveal(.shown) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reveal(.missing)
        }

        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            reveal(.missing)
        }

        private func reveal(_ outcome: ArticleLoadMonitor.Outcome) {
            let id = citationID
            let article = article
            Task { @MainActor in
                if self.state.readyID != id { self.state.readyID = id }
                if let article {
                    ArticleLoadMonitor.shared.ended(.reader, archiveID: article.archiveID, path: article.path, outcome: outcome)
                }
            }
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if let url = action.request.url, ["http", "https"].contains(url.scheme ?? "") {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        static func jsString(_ s: String) -> String { ArticleRenderer.jsString(s) }
    }
}
