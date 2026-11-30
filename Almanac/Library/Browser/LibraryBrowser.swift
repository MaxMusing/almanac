import AppKit
import SwiftUI
import WebKit

/// One screen inside the Library destination.
enum LibraryRoute: Hashable {
    case home
    case search(String)
    case article(ArticleRef)
    case map
}

struct RecentArticle: Codable, Hashable, Identifiable {
    var ref: ArticleRef
    var readAt: Date
    var id: String { ref.archiveID + "|" + ref.path }
}

/// The full-page Library: a browser-style history of routes (home, search, articles, map) with
/// back and forward, plus what the home screen shows.
@MainActor
final class LibraryBrowser: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        var route: LibraryRoute
        var scrollY: Double = 0
    }

    @Published private(set) var entries: [Entry] = [Entry(route: .home)]
    @Published private(set) var position = 0
    /// The search field's text; typing turns the current screen into search results.
    @Published private(set) var query = ""
    @Published var searchFocusToken = 0
    @Published private(set) var recents: [RecentArticle] = []
    @Published private(set) var featured: FeaturedArticle?
    @Published private(set) var loadingFeatured = false

    let page = ArticlePageController()
    let results = LibrarySearchModel()
    private let library = LibraryService.shared
    private static var recentsURL: URL { AppPaths.data.appendingPathComponent("library-recents.json") }

    init() {
        recents = Self.loadRecents()
        page.onNavigate = { [weak self] ref in self?.open(.article(ref)) }
        page.onLoaded = { [weak self] ref in self?.recordRead(ref) }
    }

    var route: LibraryRoute { entries[position].route }
    var canGoBack: Bool { position > 0 }
    var canGoForward: Bool { position < entries.count - 1 }

    var currentArticle: ArticleRef? {
        if case .article(let ref) = route { return ref }
        return nil
    }

    // MARK: Navigation

    func open(_ route: LibraryRoute) {
        guard route != self.route else {
            routeChanged()
            return
        }
        saveScroll()
        if position < entries.count - 1 { entries.removeSubrange((position + 1)...) }
        entries.append(Entry(route: route))
        position = entries.count - 1
        routeChanged()
    }

    func back() {
        guard canGoBack else { return }
        saveScroll()
        position -= 1
        routeChanged()
    }

    func forward() {
        guard canGoForward else { return }
        saveScroll()
        position += 1
        routeChanged()
    }

    func openArticle(_ ref: ArticleRef) { open(.article(ref)) }

    func openMainPage(archiveID: String) {
        guard let path = library.mainPage(archiveID: archiveID) else { return }
        open(.article(ArticleRef(archiveID: archiveID, path: path, title: library.displayName(archiveID: archiveID))))
    }

    func openRandom(archiveID: String? = nil) {
        guard let id = archiveID ?? library.primaryArchiveID else { return }
        let reader = library.reader
        Task {
            let ref = await Task.detached(priority: .userInitiated) { reader.randomArticle(in: id) }.value
            if let ref { open(.article(ref)) }
        }
    }

    /// The search field drives this: the first keystroke opens results, later ones refine them in
    /// place, and clearing the field returns to where you were.
    func search(_ text: String) {
        query = text
        results.onFreshResults = nil
        results.update(text)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .search = route {
            if trimmed.isEmpty {
                if canGoBack { back() } else { entries[position].route = .home }
            } else {
                entries[position].route = .search(text)
            }
        } else if !trimmed.isEmpty {
            open(.search(text))
        }
    }

    func focusSearch() { searchFocusToken += 1 }

    /// Return in the search field: open the highlighted result, or the top one for this query
    /// as soon as it arrives.
    func openSelectedResult() {
        guard case .search(let q) = route else { return }
        if let hit = results.selectedHit {
            results.onFreshResults = nil
            openArticle(ArticleRef(archiveID: hit.archiveID, path: hit.path, title: hit.title))
        } else if results.isPending {
            results.onFreshResults = { [weak self] in
                guard let self, case .search(let now) = self.route, now == q, self.results.selectedHit != nil else { return }
                self.openSelectedResult()
            }
        }
    }

    private func routeChanged() {
        if case .search(let q) = route {
            if query != q { query = q }
            results.update(q)
        } else if !query.isEmpty {
            query = ""
        }
        if case .article(let ref) = route {
            page.show(ref, scrollY: entries[position].scrollY)
        } else {
            page.closeFind()
        }
    }

    private func saveScroll() {
        if case .article = route { entries[position].scrollY = page.scrollY }
    }

    // MARK: Home

    func loadFeatured(force: Bool = false) {
        guard force || featured == nil, !loadingFeatured, let id = library.primaryArchiveID else { return }
        loadingFeatured = true
        let reader = library.reader
        Task {
            let found = await Task.detached(priority: .utility) { reader.featuredArticle(in: id) }.value
            featured = found ?? featured
            loadingFeatured = false
        }
    }

    private func recordRead(_ ref: ArticleRef) {
        if case .article(let current) = route, current.path == ref.path, current.archiveID == ref.archiveID,
            current.title != ref.title
        {
            entries[position].route = .article(ref)
        }
        recents.removeAll { $0.ref.archiveID == ref.archiveID && $0.ref.path == ref.path }
        recents.insert(RecentArticle(ref: ref, readAt: Date()), at: 0)
        if recents.count > 30 { recents.removeLast(recents.count - 30) }
        if let data = try? JSONEncoder().encode(recents) {
            try? data.write(to: Self.recentsURL, options: .atomic)
        }
    }

    /// Recent articles whose archive is still on this Mac.
    var visibleRecents: [RecentArticle] {
        let open = Set(library.openItems.map(\.id))
        return recents.filter { open.contains($0.ref.archiveID) }
    }

    private static func loadRecents() -> [RecentArticle] {
        guard let data = try? Data(contentsOf: recentsURL) else { return [] }
        return (try? JSONDecoder().decode([RecentArticle].self, from: data)) ?? []
    }

    /// Tour support: start from a clean history.
    func resetForTour() {
        entries = [Entry(route: .home)]
        position = 0
        query = ""
        page.forget()
    }
}

// MARK: - Article page

/// The full-page article web view. One instance lives for the whole session, so going back
/// and forward reuses it and returns to where you were reading.
@MainActor
final class ArticlePageController: NSObject, ObservableObject {
    struct Heading: Identifiable, Hashable, Sendable {
        var id: String
        var text: String
        var level: Int
    }

    @Published private(set) var ref: ArticleRef?
    @Published private(set) var title: String?
    @Published private(set) var outline: [Heading] = []
    @Published private(set) var currentSection: String?
    /// The article that has loaded, been styled and scrolled into place.
    @Published private(set) var readyRef: ArticleRef?
    @Published private(set) var failed = false

    @Published var findVisible = false
    @Published var findFocusToken = 0
    @Published private(set) var findQuery = ""
    @Published private(set) var findCount = 0
    @Published private(set) var findIndex = 0

    private(set) var scrollY: Double = 0
    var onNavigate: ((ArticleRef) -> Void)?
    var onLoaded: ((ArticleRef) -> Void)?
    private var pendingScrollY: Double = 0

    private(set) lazy var webView: WKWebView = {
        let wv = ArticleRenderer.makeWebView(mode: .page, messageHandler: WeakScriptHandler(self))
        wv.navigationDelegate = self
        return wv
    }()

    var sourceLine: String {
        guard let ref else { return "" }
        return "From \(LibraryService.shared.displayName(archiveID: ref.archiveID)) · On this Mac"
    }

    func show(_ ref: ArticleRef, scrollY: Double) {
        if ref.archiveID == self.ref?.archiveID, ref.path == self.ref?.path, readyRef != nil {
            if scrollY > 0 { webView.evaluateJavaScript("window.scrollTo(0, \(scrollY));") }
            return
        }
        closeFind()
        self.ref = ref
        title = ref.title
        outline = []
        currentSection = nil
        readyRef = nil
        failed = false
        pendingScrollY = scrollY
        self.scrollY = scrollY
        guard let url = ZimSchemeHandler.url(archiveID: ref.archiveID, path: ref.path) else { return }
        ArticleLoadMonitor.shared.began(.page, archiveID: ref.archiveID, path: ref.path)
        webView.load(URLRequest(url: url))
    }

    /// Drops the loaded page so the next `show` loads it again.
    func forget() {
        closeFind()
        ref = nil
        readyRef = nil
    }

    func scrollTo(_ heading: Heading) {
        webView.evaluateJavaScript("window.almanacPage && almanacPage.scrollTo(\(ArticleRenderer.jsString(heading.id)));")
        currentSection = heading.id
    }

    // MARK: Find

    func showFind() {
        guard readyRef != nil else { return }
        findVisible = true
        findFocusToken += 1
    }

    func closeFind() {
        guard findVisible || !findQuery.isEmpty else { return }
        findVisible = false
        findQuery = ""
        findCount = 0
        findIndex = 0
        webView.evaluateJavaScript("window.almanacFindClear && almanacFindClear();")
    }

    func find(_ query: String) {
        findQuery = query
        runFind(step: 0)
    }

    func findNext() { runFind(step: 1) }
    func findPrevious() { runFind(step: -1) }

    private func runFind(step: Int) {
        let q = findQuery
        let js = "window.almanacFind ? almanacFind(\(ArticleRenderer.jsString(q)), \(step)) : null"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, self.findQuery == q, let dict = result as? [String: Any] else { return }
                self.findCount = (dict["count"] as? NSNumber)?.intValue ?? 0
                self.findIndex = (dict["index"] as? NSNumber)?.intValue ?? 0
            }
        }
    }

    // MARK: Page events

    fileprivate func didFinish(_ webView: WKWebView) {
        guard let ref, let url = webView.url, let loaded = ArticleRenderer.article(from: url),
            loaded.archiveID == ref.archiveID
        else { return }
        let pageTitle = (webView.title?.isEmpty == false) ? webView.title! : ref.title
        title = pageTitle
        let y = pendingScrollY
        pendingScrollY = 0
        let js = """
            (function(){
              window.almanacPage.decorate(\(ArticleRenderer.jsString(sourceLine)));
              window.scrollTo(0, \(y));
              return JSON.stringify(window.almanacPage.outline());
            })();
            """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, self.ref == ref else { return }
                if let json = result as? String, let data = json.data(using: .utf8),
                    let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
                {
                    self.outline = items.compactMap { item in
                        guard let id = item["id"] as? String, let text = item["text"] as? String else { return nil }
                        return Heading(id: id, text: text, level: (item["level"] as? NSNumber)?.intValue ?? 2)
                    }
                }
                self.readyRef = ref
                ArticleLoadMonitor.shared.ended(.page, archiveID: ref.archiveID, path: ref.path, outcome: .shown)
                let resolved = ArticleRef(archiveID: ref.archiveID, path: ref.path, title: pageTitle)
                self.onLoaded?(resolved)
            }
        }
    }

    fileprivate func didFail() {
        failed = true
        readyRef = ref
        if let ref { ArticleLoadMonitor.shared.ended(.page, archiveID: ref.archiveID, path: ref.path, outcome: .missing) }
    }

    fileprivate func receive(_ body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
        switch type {
        case "section":
            let id = dict["id"] as? String
            currentSection = (id?.isEmpty ?? true) ? nil : id
        case "scroll":
            scrollY = (dict["y"] as? NSNumber)?.doubleValue ?? scrollY
        default:
            break
        }
    }
}

extension ArticlePageController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinish(webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        didFail()
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        didFail()
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url else { return decisionHandler(.allow) }
        if ["http", "https"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
            return decisionHandler(.cancel)
        }
        // Links within the page (footnotes, sections) scroll; links to other articles go through
        // the Library's own history so back and forward cover every screen.
        if action.navigationType == .linkActivated, let target = ArticleRenderer.article(from: url) {
            let current = webView.url.flatMap(ArticleRenderer.article(from:))
            if url.fragment != nil, target.path == current?.path, target.archiveID == current?.archiveID {
                return decisionHandler(.allow)
            }
            decisionHandler(.cancel)
            let title =
                target.path.split(separator: "/").last.map {
                    $0.replacingOccurrences(of: "_", with: " ")
                } ?? target.path
            onNavigate?(ArticleRef(archiveID: target.archiveID, path: target.path, title: title))
            return
        }
        decisionHandler(.allow)
    }
}

extension ArticlePageController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        receive(message.body)
    }
}

/// Keeps WebKit's user content controller from retaining the page controller.
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { target?.userContentController(controller, didReceive: message) }
    }
}
