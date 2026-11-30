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
                IconButton(systemName: "chevron.left", help: web.canGoBack ? "Back" : "Library") {
                    if web.canGoBack { web.goBack() } else { chat.readerCitation = nil }
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.readerCitation.map { web.title ?? $0.title } ?? "Library")
                    .font(DS.Font.headline)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: "wifi.slash").font(.system(size: 9, weight: .semibold))
                    Text(sourceLine)
                }
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.textTertiary)
            }
            .padding(.leading, chat.readerCitation == nil ? 8 : 2)
            Spacer(minLength: 8)
            IconButton(systemName: "xmark", help: "Close") {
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
        Button {
            if let title = web.title, var c = chat.readerCitation {
                c.title = title
                chat.readerCitation = c
            }
            chat.askAboutArticle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 13))
                Text("Ask about this article")
                    .font(DS.Font.uiMedium)
            }
            .foregroundStyle(DS.Color.textPrimary)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(Capsule().fill(DS.Color.composer))
            .overlay(Capsule().strokeBorder(DS.Color.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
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
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(DS.Color.textTertiary)
                TextField("Search your Library", text: $query)
                    .textFieldStyle(.plain)
                    .font(DS.Font.callout)
                    .focused($focused)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(DS.Color.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DS.Color.bubble))
            .padding(12)

            if query.isEmpty {
                libraryOverview
            } else if hits.isEmpty && searched == query {
                emptyResult
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(hits) { hit in
                            Button { open(hit) } label: { resultRow(hit) }
                                .buttonStyle(RowButtonStyle(radius: 10))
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
                                Citation(id: UUID().uuidString, index: 0, title: library.displayName(archiveID: item.id), path: main, archiveID: item.id, snippet: nil))
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "book.closed")
                                .font(.system(size: 15))
                                .foregroundStyle(DS.Color.textSecondary)
                                .frame(width: 32, height: 32)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DS.Color.bubble))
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
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DS.Color.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle(radius: 10))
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
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(ZimSchemeHandler(), forURLScheme: ZimSchemeHandler.scheme)
        // At document start, so the page never paints unstyled first.
        config.userContentController.addUserScript(
            WKUserScript(source: Self.styleScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        context.coordinator.highlight = citation.snippet
        context.coordinator.articleTitle = citation.title
        context.coordinator.citationID = citation.id
        state.webView = wv
        state.title = nil
        state.canGoBack = false
        if let url = ZimSchemeHandler.url(archiveID: citation.archiveID, path: citation.path) {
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
            webView.evaluateJavaScript(js) { [weak self] _, _ in self?.reveal() }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reveal()
        }

        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            reveal()
        }

        private func reveal() {
            let id = citationID
            Task { @MainActor in
                if self.state.readyID != id { self.state.readyID = id }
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

        static func jsString(_ s: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
            let arr = String(data: data, encoding: .utf8) ?? "[\"\"]"
            return String(arr.dropFirst().dropLast())
        }
    }

    static let styleScript = """
        (function(){
          var css = `
          :root { color-scheme: light dark; --background-color-base: transparent !important; }
          .mw-page-container, .mw-page-container-inner, .mw-content-container, .vector-body {
                 background: transparent !important; max-width: none !important; min-width: 0 !important;
                 margin: 0 !important; padding: 0 !important; }
          .vector-header-container, .vector-column-start, .vector-column-end, .vector-page-toolbar,
          .vector-sticky-header, #mw-head, #mw-panel, #footer, .mw-footer, #contentSub, .mw-indicators,
          .sidebar, .sidebar-list, table.sidebar { display: none !important; }
          .vector-page-titlebar, .mw-body-header, .mw-heading1 { border: none !important; box-shadow: none !important; }
          html, body, #content, #bodyContent, #mw-content-text, .mw-body, .mw-parser-output, main, article, .content {
                 background: transparent !important; }
          #content, .mw-body, main, article { max-width: none !important; margin: 0 !important; border: none !important;
                 padding-left: 0 !important; padding-right: 0 !important; box-shadow: none !important; }
          a.external, a[rel~="nofollow"] { background-image: none !important; padding-right: 0 !important; }
          a.external::after { content: none !important; }
          .sistersitebox, .side-box, .portalbox, .catlinks, #catlinks, .hatnote, .shortdescription, .reflist .mw-cite-backlink { display: none !important; }
          body { font: 15px/1.6 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif !important;
                 color: #0d0d0d !important; margin: 0 !important; padding: 20px 26px 110px !important;
                 max-width: none !important; -webkit-font-smoothing: antialiased; }
          p, li, dd, td, th, span, div { font-family: inherit !important; }
          h1, h2, h3, h4 { font-family: -apple-system, BlinkMacSystemFont, sans-serif !important; font-weight: 600 !important;
                 letter-spacing: -0.01em; line-height: 1.25 !important; border: none !important; color: inherit !important; }
          h1 { font-size: 24px !important; margin: 4px 0 12px !important; }
          h2 { font-size: 19px !important; margin: 30px 0 8px !important; }
          h3 { font-size: 16px !important; margin: 22px 0 6px !important; }
          a { color: #1d5fbf !important; text-decoration: none !important; }
          a:hover { text-decoration: underline !important; }
          img { max-width: 100% !important; height: auto !important; border-radius: 6px; }
          table { border-collapse: collapse !important; font-size: 13px !important; }
          th, td { border-color: rgba(0,0,0,.08) !important; padding: 6px 8px !important; }
          .infobox, table.infobox, .sidebar { float: none !important; width: 100% !important; max-width: 100% !important;
                 margin: 14px 0 18px !important; background: rgba(0,0,0,.025) !important;
                 border: 1px solid rgba(0,0,0,.08) !important; border-radius: 12px; overflow: hidden; }
          .mw-editsection, .noprint, .navbox, .metadata, .mbox-small, .ambox { display: none !important; }
          blockquote { border-left: 3px solid rgba(0,0,0,.15); margin-left: 0; padding-left: 14px; color: #5d5d5d; }
          mark.almanac-cite { background: rgba(255, 214, 10, .40); color: inherit; border-radius: 3px; padding: 1px 1px;
                 box-shadow: 0 0 0 2px rgba(255, 214, 10, .40); }
          @media (prefers-color-scheme: dark) {
            :root { --background-color-base: transparent !important; --color-base: #ececec !important;
                    --background-color-neutral-subtle: rgba(255,255,255,.04) !important;
                    --background-color-interactive-subtle: rgba(255,255,255,.05) !important;
                    --border-color-base: rgba(255,255,255,.12) !important; --border-color-subtle: rgba(255,255,255,.08) !important; }
            body, p, li, dd, dt, td, th, div, span, h1, h2, h3, h4, h5, h6, caption { color: #ececec !important; }
            a { color: #8ab4f8 !important; }
            th, td { border-color: rgba(255,255,255,.12) !important; }
            .infobox, table.infobox, .sidebar { background: rgba(255,255,255,.04) !important; border-color: rgba(255,255,255,.10) !important; color: inherit !important; }
            table, tr, th, td { background-color: transparent !important; color: inherit !important; }
            blockquote { color: #b4b4b4; border-color: rgba(255,255,255,.2); }
            mark.almanac-cite { background: rgba(255, 214, 10, .30); box-shadow: 0 0 0 2px rgba(255, 214, 10, .30); }
          }`;
          var s = document.createElement('style'); s.textContent = css;
          (document.head || document.documentElement).appendChild(s);
          // Move to the end of <head> once parsed so these rules still come after the page's own.
          document.addEventListener('DOMContentLoaded', function() { if (document.head) document.head.appendChild(s); });
          window.almanacHighlight = function(q, title) {
            var h1 = document.querySelector('h1');
            if (h1 && title && h1.textContent.trim().toLowerCase() === title.trim().toLowerCase()) { h1.style.display = 'none'; }
            if (!q) return false;
            var words = function(n) { if (q.length <= n) return q; var c = q.slice(0, n); var i = c.lastIndexOf(' '); return i > 12 ? c.slice(0, i) : c; };
            var tries = [words(300), words(120), words(60), words(30)];
            for (var i = 0; i < tries.length; i++) {
              var t = tries[i].trim(); if (t.length < 12) continue;
              var sel = window.getSelection(); sel.removeAllRanges();
              if (window.find(t, false, false, true, false, false, false)) {
                var r = sel.getRangeAt(0); var node = r.startContainer.parentElement;
                var mark = document.createElement('mark'); mark.className = 'almanac-cite';
                try { r.surroundContents(mark); node = mark; } catch (e) {}
                sel.removeAllRanges();
                node.scrollIntoView({block: 'center', behavior: 'instant'});
                return true;
              }
            }
            return false;
          };
        })();
        """
}

/// Serves Library content to the reader at `zim://content/<archiveID>/<path>`.
final class ZimSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "zim"

    static func url(archiveID: String, path: String) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "content"
        c.path = "/" + archiveID + "/" + path
        return c.url
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let parts = url.path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let archiveID = String(parts[0])
        let path = String(parts[1]).removingPercentEncoding ?? String(parts[1])
        MainActor.assumeIsolated {
            guard let content = LibraryService.shared.readHTML(archiveID: archiveID, path: path) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let response = URLResponse(
                url: url, mimeType: content.mime.components(separatedBy: ";").first ?? content.mime,
                expectedContentLength: content.html.count, textEncodingName: content.mime.hasPrefix("text") ? "utf-8" : nil)
            task.didReceive(response)
            task.didReceive(content.html)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
