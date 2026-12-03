import AppKit
import SwiftUI
import WebKit

/// What the map's place card shows.
enum MapSelection: Equatable {
    case place(MapPlace)
    case article(ArticlePin)

    var name: String {
        switch self {
        case .place(let p): p.name
        case .article(let a): a.title
        }
    }

    var coordinate: (lon: Double, lat: Double) {
        switch self {
        case .place(let p): (p.lon, p.lat)
        case .article(let a): (a.lon, a.lat)
        }
    }
}

/// One row in the map's search results.
enum MapSearchResult: Identifiable, Equatable {
    case place(MapPlace)
    case article(ArticlePin)

    var id: String {
        switch self {
        case .place(let p): "p:" + p.id
        case .article(let a): "a:" + a.id
        }
    }
}

/// Drives the MapLibre page: packs, theme, search, pins and the selected place. One web view
/// lives for the session so the map keeps its position.
@MainActor
final class MapController: NSObject, ObservableObject {
    @Published private(set) var ready = false
    @Published private(set) var selection: MapSelection?
    /// The Library article for the selected place, when one has the same name.
    @Published private(set) var selectionArticle: ArticleRef?
    @Published private(set) var query = ""
    @Published private(set) var results: [MapSearchResult] = []
    @Published var resultIndex = 0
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

    init(library: MapLibrary) {
        self.library = library
        super.init()
        if !UITour.isActive, let saved = UserDefaults.standard.array(forKey: "map.view") as? [Double], saved.count == 3 {
            view = (saved[0], saved[1], saved[2])
        }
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

    /// ⌘F: puts the caret in the Map page's search field (whichever field observes `searchFocusToken`).
    func focusSearch() { searchFocusToken += 1 }

    /// Places come from the place index off the main thread; results for older text are dropped.
    func search(_ text: String) {
        query = text
        resultIndex = 0
        searchTask?.cancel()
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let library else {
            results = []
            return
        }
        let near = view.map { (lon: $0.lon, lat: $0.lat) }
        let folded = q.searchFolded
        let articles = pins.filter { $0.title.searchFolded.hasPrefix(folded) }.prefix(4).map(MapSearchResult.article)
        let places = library.places
        searchTask = Task {
            let found = await places.search(q, near: near, limit: 8)
            guard !Task.isCancelled, query == text else { return }
            results = found.map(MapSearchResult.place) + articles
            resultIndex = 0
        }
    }

    func moveResult(_ delta: Int) {
        guard !results.isEmpty else { return }
        resultIndex = min(max(resultIndex + delta, 0), results.count - 1)
    }

    func chooseResult(_ result: MapSearchResult? = nil) {
        guard let result = result ?? (results.indices.contains(resultIndex) ? results[resultIndex] : nil) else { return }
        switch result {
        case .place(let p):
            select(.place(p))
            fly(lon: p.lon, lat: p.lat, zoom: p.zoom)
        case .article(let a):
            select(.article(a))
            fly(lon: a.lon, lat: a.lat, zoom: 13)
        }
        clearSearch()
    }

    func clearSearch() {
        searchTask?.cancel()
        query = ""
        results = []
    }

    func clearSelection() {
        selection = nil
        selectionArticle = nil
        call("almanacMap.select(null)")
    }

    private func select(_ s: MapSelection) {
        selection = s
        selectionArticle = nil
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
                if self.selection == s { self.selectionArticle = ref }
            }
        }
    }

    private func fly(lon: Double, lat: Double, zoom: Double) {
        call("almanacMap.flyTo(\(lon), \(lat), \(zoom))")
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
            select(.place(MapPlace(name: name, kind: kind, lon: lon, lat: lat, rank: 0, population: population)))
        case "article":
            guard let archiveID = dict["archiveID"] as? String, let path = dict["path"] as? String,
                let pin = pins.first(where: { $0.archiveID == archiveID && $0.path == path })
            else { return }
            select(.article(pin))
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
