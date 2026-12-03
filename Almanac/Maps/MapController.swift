import AppKit
import SwiftUI
import WebKit

/// Drives the MapLibre page: packs, theme, search, pins and the selected place. One web view
/// lives for the session so the map keeps its position.
@MainActor
final class MapController: NSObject, ObservableObject {
    @Published private(set) var ready = false
    @Published private(set) var selection: MapSelection?
    /// The Library article for the selected place, when one has the same name.
    @Published private(set) var selectionArticle: ArticleRef?
    /// Where the selected place was searched from, for "1.2 km from the map's centre" on its card.
    @Published private(set) var selectionAnchor: MapAnchor?
    /// The search field's text.
    @Published private(set) var query = ""
    /// Results for `resultsQuery`. They stay while a newer query is on its way, so the panel
    /// doesn't flicker between keystrokes.
    @Published private(set) var sections: [MapResultSection] = []
    @Published private(set) var resultsQuery = ""
    /// Where typed results measure their distance from: the map's centre when they were asked for.
    @Published private(set) var searchAnchor: MapAnchor?
    /// A category's nearest places, listed under the field and pinned on the map.
    @Published private(set) var nearby: MapNearby?
    /// Places and categories chosen lately, newest first.
    @Published private(set) var recents: [RecentMapSearches.Entry] = []
    /// The search field has the caret; set by the field.
    @Published var searchFocused = false
    /// The highlighted row in the panel (`rows`), for the arrow keys and Return.
    @Published var resultIndex = 0
    /// The pin emphasised on the map: the row under the pointer, or the one the arrows reached.
    @Published private(set) var hoveredID: String?
    @Published private(set) var pins: [ArticlePin] = []
    @Published private(set) var zoom: Double = 2
    /// Bumped by ⌘F on the Map page; the page's search field takes focus when it changes.
    @Published private(set) var searchFocusToken = 0

    private weak var library: MapLibrary?
    private var loaded = false
    private var dark = false
    private var view: (lon: Double, lat: Double, zoom: Double)?
    private var pinsLoaded = false
    private var searchTask: Task<Void, Never>?
    /// Recent searches persist outside tours and the unit-test host.
    private let keepsRecents: Bool

    init(library: MapLibrary) {
        self.library = library
        keepsRecents = !UITour.isActive && !AppPaths.isTestHost
        super.init()
        if !UITour.isActive, let saved = UserDefaults.standard.array(forKey: "map.view") as? [Double], saved.count == 3 {
            view = (saved[0], saved[1], saved[2])
        }
        if keepsRecents { recents = RecentMapSearches.load() }
    }

    private(set) lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        // Nothing on the map page keeps storage; nothing stays between launches.
        config.websiteDataStore = ArticleRenderer.dataStore
        config.setURLSchemeHandler(MapSchemeHandler(), forURLScheme: MapSchemeHandler.scheme)
        config.userContentController.add(WeakScriptHandler(self), name: "almanac")
        OfflineContentRules.install(in: config.userContentController)
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        // Tours capture the window even when something covers it; keep the map drawing.
        if UITour.isActive { wv.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        wv.navigationDelegate = self
        return wv
    }()

    /// Loads the page the first time the map shows; after that, catches up on the appearance.
    func appear(dark: Bool) {
        if !loaded {
            self.dark = dark
            loaded = true
            webView.load(URLRequest(url: MapSchemeHandler.pageURL))
        } else {
            setTheme(dark: dark)
        }
        loadPins()
    }

    /// Packs changed: redraw with the new set.
    func reload() {
        guard ready else { return }
        configure()
    }

    /// The page also follows the web view's own appearance, so this only has to keep it honest;
    /// the page ignores a theme it already has.
    func setTheme(dark: Bool) {
        self.dark = dark
        call("almanacMap.setTheme(\(ArticleRenderer.jsString(dark ? "dark" : "light")))")
    }

    func zoom(by delta: Double) { call("almanacMap.zoomBy(\(delta))") }

    /// Moves the map to a place, or starts it there if the page isn't up yet (UI tour stops).
    func show(lon: Double, lat: Double, zoom: Double) {
        view = (lon, lat, zoom)
        fly(lon: lon, lat: lat, zoom: zoom)
    }

    // MARK: Search

    /// The map's centre now, or where it opens: before it's been opened, the most detailed
    /// region's centre. Nil with no packs.
    var centre: (lon: Double, lat: Double)? {
        if let view { return (view.lon, view.lat) }
        guard let library, library.hasPacks else { return nil }
        let start = defaultView(library.drawOrder)
        return (start.lon, start.lat)
    }

    /// Category shortcuts the installed packs have places for.
    var shortcuts: [PlaceCategory] { PlaceCategory.shortcuts(from: library?.places.available ?? []) }

    var recentResults: [MapSearchResult] { recents.compactMap(\.result) }

    var panel: MapSearchPanel {
        MapSearchPanel.of(
            query: query, focused: searchFocused, nearby: nearby != nil, hasSuggestions: !shortcuts.isEmpty || !recents.isEmpty)
    }

    /// The panel's rows in the order the arrow keys walk them.
    var rows: [MapSearchResult] {
        switch panel {
        case .none: []
        case .suggestions: shortcuts.map(MapSearchResult.category) + recentResults
        case .results: MapResultSection.rows(sections)
        case .nearby: (nearby?.places ?? []).map(MapSearchResult.place)
        }
    }

    /// ⌘F: puts the caret in the Map page's search field (whichever field observes `searchFocusToken`).
    func focusSearch() { searchFocusToken += 1 }

    /// Places come from the place index off the main thread, a moment after typing pauses;
    /// results for older text are dropped. Editing a category's name goes back to a search.
    func search(_ text: String) {
        guard text != query else { return }
        query = text
        resultIndex = 0
        searchTask?.cancel()
        if nearby != nil { endNearby() }
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let library, let centre else {
            sections = []
            resultsQuery = text
            return
        }
        let anchor = MapAnchor(lon: centre.lon, lat: centre.lat, name: nil)
        let folded = q.searchFolded
        let articles = Array(pins.filter { $0.title.searchFolded.hasPrefix(folded) }.prefix(4))
        let places = library.places
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, query == text else { return }
            let found = await places.search(q, near: anchor.point, limit: 10)
            guard !Task.isCancelled, query == text else { return }
            sections = MapResultSection.sections(places: found, articles: articles)
            searchAnchor = anchor
            resultsQuery = text
            resultIndex = 0
        }
    }

    func moveResult(_ delta: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        resultIndex = min(max(resultIndex + delta, 0), rows.count - 1)
        if case .place(let p) = rows[resultIndex], nearby != nil { hover(p) }
    }

    /// Return, a click on a row, or a pin on the map: a place or article is selected and the
    /// map flies there; a category lists its nearest places.
    func chooseResult(_ result: MapSearchResult? = nil) {
        let rows = rows
        guard let result = result ?? (rows.indices.contains(resultIndex) ? rows[resultIndex] : nil) else { return }
        let anchor = nearby?.anchor ?? (panel == .results ? searchAnchor : nil)
        if let entry = RecentMapSearches.Entry(result) { remember(entry) }
        switch result {
        case .category(let c):
            showNearby(c)
        case .place(let p):
            // A category's list stays, to go through its places one by one.
            let listed = nearby != nil
            if !listed { clearSearch() }
            select(.place(p), anchor: anchor)
            fly(lon: p.lon, lat: p.lat, zoom: listed ? max(p.zoom, min(self.zoom, 17)) : p.zoom, beside: listed)
        case .article(let a):
            clearSearch()
            select(.article(a), anchor: anchor)
            fly(lon: a.lon, lat: a.lat, zoom: 13)
        }
    }

    /// A category's nearest places around `anchor` (the map's centre by default), listed and
    /// pinned; the map fits them once they're in.
    func showNearby(_ category: PlaceCategory, around anchor: MapAnchor? = nil) {
        guard let library, let centre else { return }
        searchTask?.cancel()
        let anchor = anchor ?? MapAnchor(lon: centre.lon, lat: centre.lat, name: nil)
        nearby = MapNearby(category: category, anchor: anchor)
        query = category.title
        sections = []
        resultsQuery = ""
        resultIndex = 0
        hoveredID = nil
        sendResults()
        let places = library.places
        searchTask = Task {
            let found = await places.nearest(
                category: category.id, to: anchor.point, limit: MapNearby.limit, maxKm: MapNearby.maxKm)
            guard !Task.isCancelled, nearby?.category == category, nearby?.anchor == anchor else { return }
            nearby?.places = found
            nearby?.loaded = true
            sendResults(fit: true)
        }
    }

    /// The pointer is over a listed place (or left it): its pin grows.
    func hover(_ place: MapPlace?) {
        guard hoveredID != place?.id else { return }
        hoveredID = place?.id
        call("almanacMap.highlight(\(ArticleRenderer.jsString(hoveredID ?? "")))")
    }

    func clearSearch() {
        searchTask?.cancel()
        query = ""
        sections = []
        resultsQuery = ""
        resultIndex = 0
        if nearby != nil { endNearby() }
    }

    func clearRecents() {
        recents = []
        if keepsRecents { RecentMapSearches.save([]) }
    }

    func clearSelection() {
        selection = nil
        selectionArticle = nil
        selectionAnchor = nil
        call("almanacMap.select(null)")
    }

    /// A place link in an answer (`MapLink`): the place, with what the index knows of it, on the
    /// map. Works before the map has been opened; it starts there.
    func open(_ link: MapLink) {
        clearSearch()
        let pinned = MapPlace(name: link.name.isEmpty ? "Place" : link.name, kind: "place", lon: link.lon, lat: link.lat, rank: 0)
        let places = library?.places
        Task {
            let found = await places?.search(pinned.name, near: (link.lon, link.lat), limit: 5) ?? []
            let place = MapPlaceMatch.indexed(pinned, among: found) ?? pinned
            select(.place(place), anchor: nil)
            show(lon: place.lon, lat: place.lat, zoom: place.kind == "place" ? 15 : place.zoom)
        }
    }

    private func endNearby() {
        nearby = nil
        hoveredID = nil
        sendResults()
    }

    private func remember(_ entry: RecentMapSearches.Entry) {
        recents = RecentMapSearches.adding(entry, to: recents)
        if keepsRecents { RecentMapSearches.save(recents) }
    }

    private func select(_ s: MapSelection, anchor: MapAnchor?) {
        selection = s
        selectionArticle = nil
        selectionAnchor = anchor
        let c = s.coordinate
        call("almanacMap.select([\(c.lon), \(c.lat)])")
        switch s {
        case .article(let pin):
            selectionArticle = pin.ref
        case .place(let place):
            let reader = LibraryService.shared.reader
            let name = place.name
            Task {
                let ref = await Task.detached(priority: .userInitiated) { reader.article(titled: name) }.value
                // A clicked label can be swapped for its indexed place meanwhile; same name.
                if self.selection?.name == name { self.selectionArticle = ref }
            }
        }
    }

    /// A label clicked on the map gets what the place index knows of it (its category, the town
    /// it's in), when the index has it.
    private func upgrade(_ clicked: MapPlace) {
        guard let places = library?.places else { return }
        Task {
            let found = await places.search(clicked.name, near: (clicked.lon, clicked.lat), limit: 5)
            guard selection == .place(clicked), let match = MapPlaceMatch.indexed(clicked, among: found) else { return }
            selection = .place(match)
            call("almanacMap.select([\(match.lon), \(match.lat)])")
        }
    }

    /// `beside`: the list is open on the left, so the place lands right of the middle.
    private func fly(lon: Double, lat: Double, zoom: Double, beside: Bool = false) {
        call("almanacMap.flyTo(\(lon), \(lat), \(zoom), \(beside ? 180 : 0))")
    }

    /// Pins for the category list, and the one emphasised.
    private func sendResults(fit: Bool = false) {
        guard ready else { return }
        let features: [[String: Any]] = (nearby?.places ?? []).map { place in
            [
                "type": "Feature",
                "geometry": ["type": "Point", "coordinates": [place.lon, place.lat]],
                "properties": [
                    "id": place.id, "name": place.name,
                    "tint": place.category.flatMap(PlaceCategory.with(id:))?.tint ?? nearby?.category.tint ?? "",
                ],
            ]
        }
        var options: [String: Any] = ["fit": fit, "hovered": hoveredID ?? ""]
        if fit, let anchor = nearby?.anchor { options["anchor"] = [anchor.lon, anchor.lat] }
        let json = { (object: Any) in
            (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        }
        call("almanacMap.setResults(\(json(["type": "FeatureCollection", "features": features])), \(json(options)))")
    }

    // MARK: Pins

    private func loadPins() {
        guard !pinsLoaded else { return }
        pinsLoaded = true
        let reader = LibraryService.shared.reader
        Task {
            pins = await ArticlePins.load(reader: reader)
            sendPins()
        }
    }

    private func sendPins() {
        guard ready else { return }
        let features: [[String: Any]] = pins.map {
            [
                "type": "Feature",
                "geometry": ["type": "Point", "coordinates": [$0.lon, $0.lat]],
                "properties": ["archiveID": $0.archiveID, "path": $0.path, "title": $0.title],
            ]
        }
        let json =
            (try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "null"
        call("almanacMap.setPins(\(json))")
    }

    // MARK: Page

    private func configure() {
        guard let library else { return }
        let packs: [[String: Any]] = library.drawOrder.map {
            ["id": $0.id, "bounds": $0.bounds, "minzoom": $0.minZoom, "maxzoom": $0.maxZoom]
        }
        let start = view ?? defaultView(library.drawOrder)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || DS.Motion.forceReduced
        // What the web view actually shows, in case an appearance change slipped past SwiftUI.
        dark = webView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let config: [String: Any] = [
            "packs": packs, "theme": dark ? "dark" : "light",
            "view": ["lon": start.lon, "lat": start.lat, "zoom": start.zoom], "reduced": reduced,
        ]
        let json = (try? JSONSerialization.data(withJSONObject: config)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        call("almanacMap.configure(\(json))")
    }

    /// The most detailed region, or Canada when there's only the overview.
    private func defaultView(_ packs: [MapPack]) -> (lon: Double, lat: Double, zoom: Double) {
        if let region = packs.last(where: { !$0.isOverview }) {
            let b = region.bounds
            let span = max(b[2] - b[0], b[3] - b[1])
            return ((b[0] + b[2]) / 2, (b[1] + b[3]) / 2, max(3, min(11, log2(360 / span) + 0.6)))
        }
        return (-85, 50, 3)
    }

    private func call(_ js: String) {
        guard ready else { return }
        webView.evaluateJavaScript(js)
    }

    fileprivate func receive(_ body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
        func num(_ k: String) -> Double? { (dict[k] as? NSNumber)?.doubleValue }
        switch type {
        case "ready":
            ready = true
            configure()
            sendPins()
            sendResults()
            if let s = selection {
                let c = s.coordinate
                call("almanacMap.select([\(c.lon), \(c.lat)])")
            }
        case "move":
            guard let lon = num("lon"), let lat = num("lat"), let z = num("zoom") else { return }
            view = (lon, lat, z)
            zoom = z
            if !UITour.isActive { UserDefaults.standard.set([lon, lat, z], forKey: "map.view") }
        case "place":
            guard let name = dict["name"] as? String, let lon = num("lon"), let lat = num("lat") else { return }
            let kind = dict["kind"] as? String ?? "place"
            let population = num("population").map { Int($0) }
            let clicked = MapPlace(name: name, kind: kind, lon: lon, lat: lat, rank: 0, population: population)
            select(.place(clicked), anchor: nil)
            upgrade(clicked)
        case "result":
            guard let id = dict["id"] as? String, let place = nearby?.places.first(where: { $0.id == id }) else { return }
            chooseResult(.place(place))
        case "article":
            guard let archiveID = dict["archiveID"] as? String, let path = dict["path"] as? String,
                let pin = pins.first(where: { $0.archiveID == archiveID && $0.path == path })
            else { return }
            select(.article(pin), anchor: nil)
        case "clear":
            clearSelection()
        case "log":
            NSLog("Almanac map: %@", dict["message"] as? String ?? "")
            if UITour.isActive { UITour.log("map: \(dict["message"] as? String ?? "")") }
        default:
            break
        }
    }
}

extension MapController: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(ExternalNavigationPolicy.allows(action) ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        webView.load(URLRequest(url: MapSchemeHandler.pageURL))
    }
}

extension MapController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        receive(message.body)
    }
}
