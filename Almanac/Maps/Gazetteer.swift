import Foundation

/// A place from a map pack: a town, a lake, a street or a point of interest.
struct MapPlace: Identifiable, Hashable, Codable, Sendable {
    /// What a place is, for grouping search results.
    enum Group: Int, Codable, Sendable, CaseIterable {
        case place, water, street, poi

        var title: String {
            switch self {
            case .place: "Places"
            case .water: "Water"
            case .street: "Streets"
            case .poi: "Points of interest"
            }
        }
    }

    var name: String
    var kind: String
    var lon: Double
    var lat: Double
    var rank: Double
    var population: Int?
    var group: Group = .place
    /// The `PlaceCategory` id of a point of interest in one ("pharmacy").
    var category: String?
    /// The nearest town or city in the same map pack ("Toronto").
    var near: String?
    /// West, south, east, north, for streets and rivers.
    var bounds: [Double]?

    var id: String { "\(name)|\(kind)|\(Int((lat * 100_000).rounded()))|\(Int((lon * 100_000).rounded()))" }

    var kindLabel: String { Self.label(kind: kind, population: population) }

    /// "City", "Street", "Drinking water": what a place of a kind is called.
    static func label(kind: String, population: Int? = nil) -> String {
        switch kind {
        case "country": return "Country"
        case "region": return "Province or state"
        case "locality": return (population ?? 0) >= 100_000 ? "City" : "Town"
        case "macrohood", "neighbourhood": return "Neighbourhood"
        case "ocean": return "Ocean"
        case "sea": return "Sea"
        case "lake": return "Lake"
        case "river": return "River"
        case "water": return "Water"
        case "street": return "Street"
        case "highway": return "Highway"
        case "path": return "Path"
        default:
            let words = kind.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    /// "Street · Toronto": what the place is and the town it's in or near.
    var subtitle: String {
        guard let near, !near.isEmpty, near != name else { return kindLabel }
        return "\(kindLabel) · \(near)"
    }

    /// Zoom to show the place at: a street or river whole, anything else by its kind.
    var zoom: Double {
        if let b = bounds, b.count == 4 {
            let span = max(b[2] - b[0], (b[3] - b[1]) * 1.4, 0.000_5)
            return min(16, max(10, log2(360 / span) - 1))
        }
        switch kind {
        case "country": return 4
        case "region": return 5.5
        case "locality": return (population ?? 0) >= 500_000 ? 10 : 12
        case "ocean", "sea": return 4
        case "lake": return 8
        case "macrohood", "neighbourhood": return 14
        case "island": return 12
        default: return 16
        }
    }
}

/// A Library article with coordinates, shown as a pin.
struct ArticlePin: Identifiable, Hashable, Codable, Sendable {
    var archiveID: String
    var path: String
    var title: String
    var lat: Double
    var lon: Double
    var id: String { archiveID + "|" + path }
    var ref: ArticleRef { ArticleRef(archiveID: archiveID, path: path, title: title) }
}

extension String {
    /// Lowercased without accents, for matching "Montréal" with "montreal".
    var searchFolded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// Offline place search over the installed map packs. Each pack's places, streets and points of
/// interest are indexed once in the background (`PlaceIndexBuilder`, one pack at a time, at
/// utility priority) into a `PlaceIndex` on disk, and searched off the main thread. Search
/// works as soon as the first pack is indexed and covers more as the others finish.
@MainActor
final class Gazetteer: ObservableObject {
    @Published private(set) var indexing = false
    /// How far indexing has got over the packs being indexed now, 0…1.
    @Published private(set) var progress: Double = 0
    /// Places with a name, over the packs indexed so far.
    @Published private(set) var count = 0

    /// The categories `nearest(category:to:)` takes, for shortcuts like "Pharmacies".
    var categories: [PlaceCategory] { PlaceCategory.all }
    /// Categories with at least `availableMinimum` places in the packs indexed so far, in
    /// `PlaceCategory.all` order: the ones worth a shortcut. Drinking water, toilets and clinics
    /// are only mapped in packs with street detail, so they come and go with the packs.
    @Published private(set) var available: [PlaceCategory] = []
    nonisolated static let availableMinimum = 3

    /// The indexes searched now, for work off the main thread (the `places` agent tool).
    var searchIndexes: [PlaceIndex] { Array(indexes.values) }

    private let folderOverride: URL?
    private lazy var folder: URL = folderOverride ?? AppPaths.placeIndexes
    private var indexes: [String: PlaceIndex] = [:]
    private var wanted: [String: (pack: MapPack, reader: PMTilesReader)] = [:]
    private var queue: [String] = []
    private var building: (id: String, task: Task<Void, Never>)?
    /// Packs removed while they were being indexed: their files go once the build stops.
    private var discard = Set<String>()
    private var sessionTotal = 0
    private var sessionDone = 0
    private var tidied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var availableTask: Task<Void, Never>?

    /// `folder` keeps the indexes somewhere else than `AppPaths.placeIndexes` (tests).
    init(folder: URL? = nil) {
        folderOverride = folder
    }

    /// Indexes packs that aren't yet, and forgets packs that are gone or changed.
    func index(packs: [MapPack], readers: [String: PMTilesReader]) {
        // The unit-test host app starts with a MapLibrary of its own; only tests that give a
        // folder of their own build indexes.
        guard folderOverride != nil || !AppPaths.isTestHost else { return }
        var current: [String: (pack: MapPack, reader: PMTilesReader)] = [:]
        for pack in packs where PlaceIndex.isSafe(packID: pack.id) {
            if let reader = readers[pack.id] { current[pack.id] = (pack, reader) }
        }
        for (id, old) in wanted where current[id]?.pack.bytes != old.pack.bytes {
            drop(id, deleteFiles: current[id] == nil)
        }
        if !tidied {
            tidied = true
            tidy(keeping: Set(current.keys))
        }
        // The world first (it's quick and covers everything), then smaller packs.
        let added = current.values.filter { wanted[$0.pack.id] == nil }.sorted { a, b in
            a.pack.isOverview != b.pack.isOverview ? a.pack.isOverview : (a.pack.bytes, a.pack.id) < (b.pack.bytes, b.pack.id)
        }
        for entry in added {
            wanted[entry.pack.id] = entry
            queue.append(entry.pack.id)
            sessionTotal += 1
        }
        runNext()
    }

    /// A pack was removed: stop indexing it and delete its index.
    func forget(packID: String) {
        drop(packID, deleteFiles: true)
        runNext()
    }

    /// Returns once nothing is waiting to be indexed.
    func indexed() async {
        guard indexing || building != nil || !queue.isEmpty else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    // MARK: Searching

    /// Best matches first: the whole name, then its start, then the start of its words; bigger
    /// and nearer places win ties. A category word ("pharmacy", "gas") also brings up the
    /// nearest of that kind around `near`.
    func search(_ query: String, near: (lon: Double, lat: Double)? = nil, limit: Int = 10) async -> [MapPlace] {
        let indexes = Array(indexes.values)
        guard !indexes.isEmpty, !PlaceSearch.words(query).isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            Self.search(query, near: near, limit: limit, in: indexes)
        }.value
    }

    /// A category's places nearest a point, nearest first, within `maxKm`.
    func nearest(category: String, to point: (lon: Double, lat: Double), limit: Int = 10, maxKm: Double = 50) async -> [MapPlace] {
        let indexes = Array(indexes.values)
        guard !indexes.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            Self.nearest(category: category, to: point, limit: limit, maxKm: maxKm, in: indexes).map(\.place)
        }.value
    }

    /// Categories with at least `minimum` places across `indexes`.
    nonisolated static func categories(withAtLeast minimum: Int, in indexes: [PlaceIndex]) -> [PlaceCategory] {
        let world: [Double] = [-180, -90, 180, 90]
        return PlaceCategory.all.filter { category in
            var found = 0
            for index in indexes {
                found += index.places(category: category.id, in: world, limit: minimum - found).count
                if found >= minimum { return true }
            }
            return false
        }
    }

    nonisolated static func search(
        _ query: String, near: (lon: Double, lat: Double)?, limit: Int, in indexes: [PlaceIndex]
    ) -> [MapPlace] {
        var candidates = indexes.flatMap { $0.candidates(matching: query, near: near) }
        if let near {
            let q = PlaceSearch.normalized(query)
            for category in PlaceCategory.matching(query).prefix(2) {
                // Named outright ("pharmacy") they lead; half typed ("pharm") they join in.
                let boost: Double = category.isNamed(by: q) ? 100 : 30
                for var c in nearest(category: category.id, to: near, limit: 3, maxKm: 25, in: indexes) {
                    c.boost = boost
                    candidates.append(c)
                }
            }
        }
        return PlaceSearch.ranked(candidates, query: query, near: near, limit: limit)
    }

    /// Looks 2 km around, then 8, 32 and `maxKm`, until it has `limit`.
    nonisolated static func nearest(
        category: String, to point: (lon: Double, lat: Double), limit: Int, maxKm: Double, in indexes: [PlaceIndex]
    ) -> [PlaceSearch.Candidate] {
        var radius = min(2, maxKm)
        while true {
            let box = PlaceIndex.box(around: point, km: radius)
            let found = indexes.flatMap { $0.places(category: category, in: box, limit: 5000) }
                .map { (candidate: $0, meters: PlaceDistance.meters(from: point, to: $0.place)) }
                .filter { $0.meters <= radius * 1000 }
                .sorted { $0.meters < $1.meters }
            let kept = PlaceSearch.distinctCandidates(found.map(\.candidate), limit: limit)
            if kept.count >= limit || radius >= maxKm { return kept }
            radius = min(maxKm, radius * 4)
        }
    }

    // MARK: Indexing

    private func runNext() {
        guard building == nil else { return }
        guard let id = queue.first, let entry = wanted[id] else {
            indexing = false
            progress = sessionTotal > 0 ? 1 : progress
            sessionTotal = 0
            sessionDone = 0
            count = indexes.values.reduce(0) { $0 + $1.count }
            let waiting = waiters
            waiters = []
            for waiter in waiting { waiter.resume() }
            return
        }
        queue.removeFirst()
        indexing = true
        let folder = folder
        let (pack, reader) = entry
        let task = Task.detached(priority: .utility) {
            let options = PlaceIndexBuilder.Options(progress: { p in
                Task { @MainActor in self.setProgress(p, id: id) }
            })
            let index = PlaceIndexBuilder.openOrBuild(pack: pack, reader: reader, folder: folder, options: options)
            await self.finished(id: id, bytes: pack.bytes, index: index)
        }
        building = (id, task)
        setProgress(0, id: id)
    }

    private func setProgress(_ fraction: Double, id: String) {
        guard building?.id == id, sessionTotal > 0 else { return }
        progress = min(1, (Double(sessionDone) + fraction) / Double(sessionTotal))
    }

    private func finished(id: String, bytes: Int64, index: PlaceIndex?) {
        building = nil
        sessionDone += 1
        if discard.remove(id) != nil {
            PlaceIndex.remove(packID: id, in: folder)
        } else if let index, wanted[id]?.pack.bytes == bytes {
            indexes[id] = index
            count = indexes.values.reduce(0) { $0 + $1.count }
            refreshAvailable()
        }
        runNext()
    }

    private func drop(_ id: String, deleteFiles: Bool) {
        wanted[id] = nil
        indexes[id] = nil
        if let i = queue.firstIndex(of: id) {
            queue.remove(at: i)
            sessionTotal = max(0, sessionTotal - 1)
        }
        if building?.id == id {
            building?.task.cancel()
            if deleteFiles { discard.insert(id) }
        } else if deleteFiles {
            PlaceIndex.remove(packID: id, in: folder)
        }
        count = indexes.values.reduce(0) { $0 + $1.count }
        refreshAvailable()
    }

    private func refreshAvailable() {
        let indexes = Array(indexes.values)
        availableTask?.cancel()
        availableTask = Task {
            let found = await Task.detached(priority: .utility) {
                Self.categories(withAtLeast: Self.availableMinimum, in: indexes)
            }.value
            if !Task.isCancelled, found != available { available = found }
        }
    }

    /// Once per launch: indexes of packs that are no longer installed, and the JSON place
    /// lists earlier versions cached.
    private func tidy(keeping ids: Set<String>) {
        let folder = folder
        let legacy = folderOverride == nil ? AppPaths.cache : nil
        Task.detached(priority: .utility) {
            for id in PlaceIndex.indexedPackIDs(in: folder) where !ids.contains(id) {
                PlaceIndex.remove(packID: id, in: folder)
            }
            guard let legacy, let names = try? FileManager.default.contentsOfDirectory(atPath: legacy.path) else { return }
            for name in names where name.hasPrefix("places-") && name.hasSuffix(".json") {
                try? FileManager.default.removeItem(at: legacy.appendingPathComponent(name))
            }
        }
    }
}

/// Library articles with coordinates, found by scanning each collection once and cached.
enum ArticlePins {
    static func load(reader: LibraryReader) async -> [ArticlePin] {
        await Task.detached(priority: .utility) {
            var out: [ArticlePin] = []
            for id in reader.archiveIDs {
                let cache = AppPaths.cache.appendingPathComponent("geo-\(id).json")
                if let data = try? Data(contentsOf: cache), let pins = try? JSONDecoder().decode([ArticlePin].self, from: data) {
                    out += pins
                    continue
                }
                guard let archive = reader.zim.archive(withID: id) else { continue }
                let pins = archive.geoArticlesScanning(atMost: 250_000).map {
                    ArticlePin(archiveID: id, path: $0.path, title: $0.title, lat: $0.latitude, lon: $0.longitude)
                }
                if let data = try? JSONEncoder().encode(pins) { try? data.write(to: cache, options: .atomic) }
                out += pins
            }
            return out
        }.value
    }
}
