import AppKit
import SwiftUI
import WebKit

/// One screen inside the Library destination.
enum LibraryRoute: Hashable {
    case home
    case search(String)
    case article(ArticleRef)
    /// One of the user's own files (My files), shown natively rather than as a web page.
    case myFile(ArticleRef)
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
        page.onRedirect = { [weak self] ref in self?.redirect(to: ref) }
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

    func openArticle(_ ref: ArticleRef) { open(MyFilesIndex.owns(ref.archiveID) ? .myFile(ref) : .article(ref)) }

    /// A page that forwards to another article stands in for it in the history, so back
    /// doesn't land on the forwarding page and get sent straight forward again.
    private func redirect(to ref: ArticleRef) {
        guard case .article = route else { return }
        entries[position].route = .article(ref)
        entries[position].scrollY = 0
        routeChanged()
    }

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
///
/// Only the load started by the latest `show` counts: callbacks from loads it replaced are
/// ignored, and so are cancellations. The article is shown as soon as its text and styles are
/// in (images keep arriving after). A load that stalls is retried once, and a crashed web
/// content process reloads the page, so the screen never stays blank.
@MainActor
final class ArticlePageController: NSObject, ObservableObject {
    struct Heading: Identifiable, Hashable, Sendable {
        var id: String
        var text: String
        var level: Int
    }

    enum Problem: Equatable {
        /// The article isn't in any open collection.
        case missing
        /// It didn't load after a retry.
        case stalled
    }

    @Published private(set) var ref: ArticleRef?
    @Published private(set) var title: String?
    @Published private(set) var outline: [Heading] = []
    @Published private(set) var currentSection: String?
    /// The article that has loaded, been styled and scrolled into place.
    @Published private(set) var readyRef: ArticleRef?
    @Published private(set) var problem: Problem?
    var failed: Bool { problem != nil }

    @Published var findVisible = false
    @Published var findFocusToken = 0
    @Published private(set) var findQuery = ""
    @Published private(set) var findCount = 0
    @Published private(set) var findIndex = 0

    private(set) var scrollY: Double = 0
    var onNavigate: ((ArticleRef) -> Void)?
    var onRedirect: ((ArticleRef) -> Void)?
    var onLoaded: ((ArticleRef) -> Void)?
    private var pendingScrollY: Double = 0
    /// The section a link or redirect pointed at, for the next `show`.
    private var nextFragment: String?
    /// The section to open the current article at instead of a scroll position.
    private var fragment: String?
    /// Articles this controller asked the web view to load whose navigation hasn't been decided.
    /// One replaced by a later `show` can still come through and mustn't count as the page's own.
    private var requested: [String] = []
    /// The load for `ref`; callbacks for any other navigation are stale.
    private var navigation: WKNavigation?
    private var revealing: ArticleRef?
    private var watchdog: Task<Void, Never>?
    /// Automatic reloads of `ref` (after a stall or a crash), so a page that keeps failing stops.
    private var retries = 0

    /// How long a load may take before it's checked and retried, then given up on.
    static let stallCheck: Duration = .seconds(4)
    static let giveUp: Duration = .seconds(10)

    private(set) lazy var webView: WKWebView = {
        let wv = ArticleRenderer.makeWebView(mode: .page, messageHandler: WeakScriptHandler(self))
        wv.navigationDelegate = self
        return wv
    }()

    var sourceLine: String {
        guard let ref else { return "" }
        let library = LibraryService.shared
        // An old edition says so, quietly: "From Wikipedia · Edition from Mar 2024 · On this Mac".
        let hint = library.citationSource(archiveID: ref.archiveID).ageHint().map { " · \($0)" } ?? ""
        return "From \(library.displayName(archiveID: ref.archiveID))\(hint) · On this Mac"
    }

    func show(_ ref: ArticleRef, scrollY: Double) {
        let fragment = nextFragment
        nextFragment = nil
        if ref.archiveID == self.ref?.archiveID, ref.path == self.ref?.path, readyRef != nil, problem == nil {
            if let fragment {
                webView.evaluateJavaScript("window.almanacPage && almanacPage.scrollTo(\(ArticleRenderer.jsString(fragment)));")
            } else if scrollY > 0 {
                webView.evaluateJavaScript("window.scrollTo(0, \(scrollY));")
            }
            return
        }
        self.fragment = fragment
        closeFind()
        self.ref = ref
        title = ref.title
        // The outline stays (hidden) until the new page's replaces it, so the contents column
        // doesn't go and come back, resizing the page, on every open.
        currentSection = nil
        pendingScrollY = scrollY
        self.scrollY = scrollY
        retries = 0
        load()
    }

    /// Loads `ref` again after it failed to load.
    func retry() {
        guard ref != nil else { return }
        retries = 0
        load()
    }

    /// Tour support: the screen for an article that didn't open.
    func showStalledForTour() {
        watchdog?.cancel()
        problem = .stalled
        readyRef = ref
    }

    /// Drops the loaded page so the next `show` loads it again.
    func forget() {
        closeFind()
        watchdog?.cancel()
        ref = nil
        readyRef = nil
        problem = nil
        navigation = nil
    }

    private func load() {
        guard let ref, var url = ZimSchemeHandler.url(archiveID: ref.archiveID, path: ref.path) else { return }
        if let fragment, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.fragment = fragment
            url = parts.url ?? url
        }
        readyRef = nil
        revealing = nil
        problem = nil
        ArticleLoadMonitor.shared.began(.page, archiveID: ref.archiveID, path: ref.path)
        requested.append(ref.archiveID + "/" + ref.path)
        if requested.count > 8 { requested.removeFirst() }
        OfflineContentRules.whenReady(
            load: { [weak self, url] in
                guard let self, self.ref == ref else { return }
                self.navigation = self.webView.load(URLRequest(url: url))
            },
            blocked: { [weak self] in self?.rulesUnavailable(ref) })
        watch(ref)
    }

    /// The offline rules couldn't be compiled, so the article wasn't loaded: "This page didn't
    /// open", whose Try Again compiles them again.
    private func rulesUnavailable(_ ref: ArticleRef) {
        guard self.ref == ref, readyRef != ref else { return }
        watchdog?.cancel()
        problem = .stalled
        readyRef = ref
        ArticleLoadMonitor.shared.ended(.page, archiveID: ref.archiveID, path: ref.path, outcome: .missing)
    }

    private func watch(_ ref: ArticleRef) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: Self.stallCheck)
            guard let self, !Task.isCancelled, self.ref == ref, self.readyRef == nil, self.problem == nil else { return }
            // The page may be there with its ready message lost; ask it directly.
            let state = await self.webView.evaluateString("document.readyState + ' ' + location.href", timeout: .seconds(1))
            guard !Task.isCancelled, self.ref == ref, self.readyRef == nil else { return }
            if let state, !state.hasPrefix("loading"),
                ArticleRenderer.url(URL(string: String(state.drop { $0 != " " }.dropFirst())), shows: ref.archiveID, ref.path)
            {
                self.reveal(ref)
                return
            }
            if self.retries == 0 {
                self.retries += 1
                self.load()
                return
            }
            try? await Task.sleep(for: Self.giveUp)
            guard !Task.isCancelled, self.ref == ref, self.readyRef == nil, self.problem == nil else { return }
            self.problem = .stalled
            self.readyRef = ref
            ArticleLoadMonitor.shared.ended(.page, archiveID: ref.archiveID, path: ref.path, outcome: .missing)
        }
    }

    func scrollTo(_ heading: Heading) {
        webView.evaluateJavaScript("window.almanacPage && almanacPage.scrollTo(\(ArticleRenderer.jsString(heading.id)));")
        currentSection = heading.id
    }

    // MARK: Find

    func showFind() {
        guard readyRef != nil, problem == nil else { return }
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

    /// Styles the page, restores the scroll position and shows it. Runs once per load, on the
    /// page's ready message or, failing that, when the load finishes.
    ///
    /// The outline decides whether the contents column is beside the page, which changes the
    /// page's width. So the outline is published first, the page gets to lay out and draw at its
    /// final width, and only then is it scrolled into place and shown: nothing reflows on screen.
    private func reveal(_ ref: ArticleRef) {
        guard self.ref == ref, readyRef == nil, revealing != ref, problem == nil,
            ArticleRenderer.url(webView.url, shows: ref.archiveID, ref.path)
        else { return }
        revealing = ref
        let pageTitle = (webView.title?.isEmpty == false) ? webView.title! : ref.title
        title = pageTitle
        let place =
            fragment.map { "window.almanacPage.scrollTo(\(ArticleRenderer.jsString($0)));" }
            ?? "window.scrollTo(0, \(pendingScrollY));"
        fragment = nil
        let decorate = """
            (function(){
              window.almanacPage.decorate(\(ArticleRenderer.jsString(sourceLine)));
              \(LibraryService.shared.attribution(archiveID: ref.archiveID).script)
              return JSON.stringify(window.almanacPage.outline());
            })();
            """
        Task { [weak self] in
            guard let self else { return }
            let json = await self.webView.evaluateString(decorate, timeout: .seconds(2))
            guard self.ref == ref, self.revealing == ref else { return }
            let headings = Self.headings(fromJSON: json)
            let resizes = Self.showsContents(headings) != Self.showsContents(self.outline)
            self.outline = headings
            if resizes {
                // SwiftUI resizes the web view on its next pass; then let the page draw at that width.
                try? await Task.sleep(for: .milliseconds(16))
                await self.webView.nextFrames(timeout: .milliseconds(150))
                guard self.ref == ref, self.revealing == ref else { return }
            }
            _ = await self.webView.evaluateString("(function(){ \(place) return ''; })();", timeout: .seconds(1))
            await self.webView.nextFrames(timeout: .milliseconds(100))
            guard self.ref == ref, self.revealing == ref else { return }
            self.watchdog?.cancel()
            self.readyRef = ref
            ArticleLoadMonitor.shared.ended(.page, archiveID: ref.archiveID, path: ref.path, outcome: .shown)
            self.onLoaded?(ArticleRef(archiveID: ref.archiveID, path: ref.path, title: pageTitle))
        }
    }

    /// Fewest headings for a contents column beside the article (when the window is wide enough).
    nonisolated static let contentsMinHeadings = 3

    nonisolated static func showsContents(_ outline: [Heading]) -> Bool {
        outline.count >= contentsMinHeadings
    }

    /// The page script's `outline()` result: `[{id, text, level}]` as JSON.
    nonisolated static func headings(fromJSON json: String?) -> [Heading] {
        guard let data = json?.data(using: .utf8),
            let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return items.compactMap { item in
            guard let id = item["id"] as? String, let text = item["text"] as? String else { return nil }
            return Heading(id: id, text: text, level: (item["level"] as? NSNumber)?.intValue ?? 2)
        }
    }

    fileprivate func didFinish(_ navigation: WKNavigation?) {
        guard let ref, navigation === self.navigation else { return }
        if readyRef == ref {
            // Pictures above the old position can move it while they load; put it back.
            if pendingScrollY > 0, abs(scrollY - pendingScrollY) < 1 {
                webView.evaluateJavaScript("window.scrollTo(0, \(pendingScrollY));")
            }
            pendingScrollY = 0
        } else {
            reveal(ref)
        }
    }

    fileprivate func didFail(_ navigation: WKNavigation?, error: Error) {
        guard let ref, navigation === self.navigation, !Self.isCancellation(error), readyRef != ref else { return }
        watchdog?.cancel()
        problem = .missing
        readyRef = ref
        ArticleLoadMonitor.shared.ended(.page, archiveID: ref.archiveID, path: ref.path, outcome: .missing)
    }

    fileprivate func webContentTerminated() {
        ArticleLoadMonitor.shared.webContentTerminated(.page)
        guard ref != nil else { return }
        pendingScrollY = scrollY
        guard retries < 3 else {
            problem = .stalled
            return
        }
        retries += 1
        load()
    }

    fileprivate func receive(_ body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
        switch type {
        case "ready":
            if let ref, let href = dict["href"] as? String,
                ArticleRenderer.url(URL(string: href), shows: ref.archiveID, ref.path)
            {
                reveal(ref)
            }
        case "section":
            let id = dict["id"] as? String
            currentSection = (id?.isEmpty ?? true) ? nil : id
        case "scroll":
            scrollY = (dict["y"] as? NSNumber)?.doubleValue ?? scrollY
        default:
            break
        }
    }

    /// A load that was replaced or stopped, which isn't a failure of the article.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        let e = error as NSError
        return (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled)
            || (e.domain == "WebKitErrorDomain" && e.code == 102)
    }
}

extension ArticlePageController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinish(navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        didFail(navigation, error: error)
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        didFail(navigation, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webContentTerminated()
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard ExternalNavigationPolicy.allows(action), let url = action.request.url else { return decisionHandler(.cancel) }
        guard action.targetFrame?.isMainFrame != false, let target = ArticleRenderer.article(from: url) else {
            return decisionHandler(.allow)
        }
        let key = target.archiveID + "/" + target.path
        let requestedHere = action.navigationType == .other && requested.contains(key)
        if requestedHere { requested.removeAll { $0 == key } }
        switch Self.decide(url, type: action.navigationType, showing: ref, requested: requestedHere) {
        case .allow:
            decisionHandler(.allow)
        case .ignore:
            decisionHandler(.cancel)
        case .open(let next, let fragment):
            decisionHandler(.cancel)
            nextFragment = fragment
            onNavigate?(next)
        case .replace(let next, let fragment):
            decisionHandler(.cancel)
            nextFragment = fragment
            onRedirect?(next)
        }
    }
}

extension ArticlePageController {
    enum NavigationDecision: Equatable {
        /// Let the web view go there: the article being shown, or a section of it.
        case allow
        /// A load a later `show` replaced.
        case ignore
        /// Open another article as a new step in the Library's history.
        case open(ArticleRef, fragment: String?)
        /// The page forwarded to another article, which takes its place in the history.
        case replace(ArticleRef, fragment: String?)
    }

    /// What a main-frame navigation in the article web view should do. Links within the page
    /// (footnotes, sections) scroll. Anything else that would take the web view to another article
    /// goes through the Library's own history, so back and forward cover every screen and only
    /// loads started by `show` are ever in flight. `requested` says `show` asked for this article.
    nonisolated static func decide(
        _ url: URL, type: WKNavigationType, showing ref: ArticleRef?, requested: Bool
    ) -> NavigationDecision {
        guard let target = ArticleRenderer.article(from: url) else { return .allow }
        if let ref, target.archiveID == ref.archiveID, target.path == ref.path,
            type != .linkActivated || url.fragment != nil
        {
            return .allow
        }
        if requested { return .ignore }
        let title = target.path.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? target.path
        let next = ArticleRef(archiveID: target.archiveID, path: target.path, title: title)
        // A navigation the reader didn't start (a forwarding page's refresh or script).
        if type == .other, ref != nil { return .replace(next, fragment: url.fragment) }
        return .open(next, fragment: url.fragment)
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

extension WKWebView {
    /// Evaluates `js` to a string, giving up after `timeout` (a hung or crashed page never answers).
    func evaluateString(_ js: String, timeout: Duration) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let once = ResumeOnce(continuation)
            evaluateJavaScript(js) { result, _ in once.resume(result as? String) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }
}

extension WKWebView {
    /// Returns once the page has drawn two more frames, so a resize or scroll made before the call
    /// is on screen; or after `timeout`, for a page that isn't drawing.
    func nextFrames(timeout: Duration) async {
        let js = """
            await new Promise(function(done) {
              var timer = setTimeout(done, 250);
              requestAnimationFrame(function() { requestAnimationFrame(function() { clearTimeout(timer); done(); }); });
            });
            return '';
            """
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let once = ResumeOnce(continuation)
            callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { _ in once.resume(nil) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }
}

/// Resumes a continuation from whichever of two callbacks comes first. Main actor only.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<String?, Never>?
    init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }

    func resume(_ value: String?) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
