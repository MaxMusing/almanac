import Combine
import CryptoKit
import Foundation
import WebKit

extension AppPaths {
    /// Map packs (`<id>.pmtiles`) and the fonts and sprites they share.
    static var maps: URL {
        let url = root.appendingPathComponent("maps", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    static var mapAssets: URL { maps.appendingPathComponent("assets", isDirectory: true) }
}

/// An installed map pack.
struct MapPack: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var file: URL
    var bytes: Int64
    /// West, south, east, north.
    var bounds: [Double]
    var minZoom: Int
    var maxZoom: Int
    var isOverview: Bool
}

/// Offline maps: the installed packs, their shared assets, place search and the map view.
@MainActor
final class MapLibrary: ObservableObject {
    static let shared = MapLibrary()

    @Published private(set) var packs: [MapPack] = []
    @Published private(set) var assetsReady = false
    private(set) var readers: [String: PMTilesReader] = [:]
    let places = Gazetteer()
    private(set) lazy var controller = MapController(library: self)
    private var catalog: Catalog?
    private var placesChanged: AnyCancellable?

    init() {
        placesChanged = places.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var hasPacks: Bool { !packs.isEmpty }

    /// Packs that draw on top of others come later: the overview first, then regions by detail.
    var drawOrder: [MapPack] {
        packs.sorted { a, b in
            a.isOverview != b.isOverview ? a.isOverview : (a.maxZoom, a.id) < (b.maxZoom, b.id)
        }
    }

    func configure(catalog: Catalog) {
        self.catalog = catalog
        refresh()
    }

    func refresh() {
        let files =
            ((try? FileManager.default.contentsOfDirectory(at: AppPaths.maps, includingPropertiesForKeys: [.fileSizeKey]))
            ?? []).filter { $0.pathExtension == "pmtiles" }
        var found: [MapPack] = []
        var readers: [String: PMTilesReader] = [:]
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            guard let reader = self.readers[id] ?? (try? PMTilesReader(url: file)) else { continue }
            let h = reader.header
            let item = catalog?.library.first { $0.id == id }
            found.append(
                MapPack(
                    id: id, name: item?.name ?? id, file: file, bytes: Int64(reader.fileSize),
                    bounds: [h.minLon, h.minLat, h.maxLon, h.maxLat], minZoom: Int(h.minZoom), maxZoom: Int(h.maxZoom),
                    isOverview: item?.map?.overview ?? (h.maxLon - h.minLon > 300)))
            readers[id] = reader
        }
        self.readers = readers
        packs = found.sorted { $0.name < $1.name }
        assetsReady = Self.assetsInstalled(catalog?.mapAssets)
        places.index(packs: packs, readers: readers)
    }

    func pack(for item: CatalogLibraryItem) -> MapPack? { packs.first { $0.id == item.id } }

    func remove(_ id: String) {
        guard let pack = packs.first(where: { $0.id == id }) else { return }
        readers[id] = nil
        try? FileManager.default.removeItem(at: pack.file)
        places.forget(packID: id)
        refresh()
        controller.reload()
    }

    // MARK: Installing

    /// Downloads a map pack (and the shared fonts and sprites, the first time) through the
    /// download manager, so it shows in the sidebar and Settings like any Library item.
    func install(_ item: CatalogLibraryItem, downloads: DownloadManager) async throws {
        guard let map = item.map, let catalog else { return }
        if pack(for: item) != nil { return }
        let assets = catalog.mapAssets
        let missing = Self.assetsNeeded(by: map, in: assets).filter {
            !FileManager.default.fileExists(atPath: AppPaths.mapAssets.appendingPathComponent($0.path).path)
        }
        let assetBytes = missing.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let groupID = item.id
        let label = item.name.hasSuffix(" map") ? item.name : "\(item.name) map"
        downloads.beginGroup(id: groupID, label: label, totalBytes: (item.bytes ?? 0) + assetBytes)
        do {
            if let assets, !missing.isEmpty {
                for file in missing {
                    let path = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.path
                    guard let url = URL(string: assets.base + path) else { continue }
                    _ = try await downloads.download(
                        id: "\(groupID):\(file.path)", label: label, group: groupID, from: url,
                        to: AppPaths.mapAssets.appendingPathComponent(file.path), expectedBytes: file.bytes,
                        sha256: file.sha256)
                }
                assetsReady = Self.assetsInstalled(assets)
            }
            let final = AppPaths.maps.appendingPathComponent("\(item.id).pmtiles")
            let staging = AppPaths.downloads.appendingPathComponent("\(item.id).pmtiles.part")
            if let extract = map.extract, let source = URL(string: map.url) {
                try await build(
                    item: item, map: map, extract: extract, source: source, staging: staging, groupID: groupID,
                    downloads: downloads)
            } else if let url = URL(string: map.url) {
                // A whole prebuilt file, resumed and verified against its sha256 by the download
                // manager. A staging file with a journal is an unfinished range extract, not a pack.
                let journal = staging.appendingPathExtension("journal")
                if FileManager.default.fileExists(atPath: journal.path) {
                    try? FileManager.default.removeItem(at: staging)
                    try? FileManager.default.removeItem(at: journal)
                }
                _ = try await downloads.download(
                    id: "\(groupID):pack", label: label, group: groupID, from: url, to: staging,
                    expectedBytes: item.bytes, sha256: map.sha256)
            }
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: staging, to: final)
            downloads.finishGroup(id: groupID, error: nil)
            refresh()
            controller.reload()
        } catch {
            downloads.finishGroup(id: groupID, error: error)
            throw error
        }
    }

    private func build(
        item: CatalogLibraryItem, map: CatalogMapPack, extract: MapExtract, source: URL, staging: URL, groupID: String,
        downloads: DownloadManager
    ) async throws {
        let extractor = PMTilesExtractor(source: source, extract: extract, sourceBytes: map.sourceBytes, etag: map.etag)
        let plan = try await extractor.plan()
        if let bytes = item.bytes, plan.totalBytes != bytes { throw PMTilesExtractor.Failure.sourceChanged }
        if let index = map.indexSha256, plan.indexSHA256 != index { throw PMTilesExtractor.Failure.sourceChanged }
        let journal = staging.appendingPathExtension("journal")
        let indexBytes = Int64(plan.index.count)
        try await extractor.run(plan, output: staging, journal: journal) { written in
            Task { @MainActor in downloads.setInFlight(indexBytes + written, group: groupID) }
        }
        if let sha = map.sha256 {
            downloads.setGroupState(groupID, .verifying)
            let ok = await Task.detached(priority: .utility) { Self.sha256(of: staging) == sha }.value
            guard ok else {
                try? FileManager.default.removeItem(at: staging)
                try? FileManager.default.removeItem(at: journal)
                throw URLError(.cannotDecodeContentData)
            }
        }
        try? FileManager.default.removeItem(at: journal)
    }

    nonisolated static func sha256(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The fonts and sprites every pack uses, plus the fonts for the scripts this one's labels are in.
    nonisolated static func assetsNeeded(by map: CatalogMapPack, in assets: CatalogMapAssets?) -> [CatalogFile] {
        let scripts = Set(map.scripts ?? [])
        return (assets?.files ?? []).filter { file in file.scripts.map { !scripts.isDisjoint(with: $0) } ?? true }
    }

    /// Whether the shared fonts and sprites are in place (fonts for other scripts come with the packs that need them).
    private static func assetsInstalled(_ assets: CatalogMapAssets?) -> Bool {
        guard let assets else { return false }
        return assets.files.filter { $0.scripts == nil }.allSatisfy {
            FileManager.default.fileExists(atPath: AppPaths.mapAssets.appendingPathComponent($0.path).path)
        }
    }
}

extension DownloadManager {
    func setGroupState(_ id: String, _ state: DownloadGroup.State) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].state = state
        refreshTimeLeft()
    }

    /// Progress from work the manager doesn't run itself, like building a map pack.
    func setInFlight(_ bytes: Int64, group id: String) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].inFlightBytes = bytes
        if groups[i].state != .paused { groups[i].state = .running }
        refreshTimeLeft()
    }
}

// MARK: - Serving the map page

/// Serves the map page, tiles, fonts and sprites to the map's web view at `almanac-map://app/…`.
/// Everything comes from the app bundle or the maps folder; nothing touches the network.
/// WebKit calls in on the main thread, and `stopped` is only touched there.
final class MapSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    nonisolated static let scheme = "almanac-map"
    nonisolated static let pageURL = URL(string: "almanac-map://app/page/map.html")!

    private let queue = DispatchQueue(label: "almanac.map-tiles", qos: .userInitiated, attributes: .concurrent)
    private var stopped = Set<ObjectIdentifier>()

    private final class TaskBox: @unchecked Sendable {
        let task: any WKURLSchemeTask
        init(_ task: any WKURLSchemeTask) { self.task = task }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let parts = url.path.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        let readers = MainActor.assumeIsolated { MapLibrary.shared.readers }
        let id = ObjectIdentifier(task)
        let box = TaskBox(task)
        queue.async { [weak self] in
            let (status, type, body) = Self.respond(parts, readers: readers)
            DispatchQueue.main.async {
                let task = box.task
                guard let self, !self.stopped.contains(id) else {
                    self?.stopped.remove(id)
                    return
                }
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": type, "Content-Length": "\(body.count)", "Access-Control-Allow-Origin": "*"])!
                task.didReceive(response)
                if !body.isEmpty { task.didReceive(body) }
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    nonisolated private static func respond(_ parts: [String], readers: [String: PMTilesReader]) -> (Int, String, Data) {
        guard let kind = parts.first else { return (404, "text/plain", Data()) }
        switch kind {
        case "page" where parts.count == 2:
            guard isSafeSegment(parts[1]) else { return (404, "text/plain", Data()) }
            let name = parts[1] as NSString
            guard let url = Bundle.main.url(forResource: name.deletingPathExtension, withExtension: name.pathExtension),
                let data = try? Data(contentsOf: url)
            else { return (404, "text/plain", Data()) }
            let types = ["html": "text/html", "js": "text/javascript", "css": "text/css"]
            return (200, types[name.pathExtension] ?? "application/octet-stream", data)
        case "tiles" where parts.count == 5:
            let y = (parts[4] as NSString).deletingPathExtension
            guard let reader = readers[parts[1]], let z = Int(parts[2]), let x = Int(parts[3]), let y = Int(y) else {
                return (404, "text/plain", Data())
            }
            guard let tile = reader.tile(z: z, x: x, y: y) else { return (204, "application/x-protobuf", Data()) }
            return (200, "application/x-protobuf", tile)
        case "fonts" where parts.count == 3:
            guard isSafeSegment(parts[1]), isSafeSegment(parts[2]) else { return (404, "text/plain", Data()) }
            let file = AppPaths.mapAssets.appendingPathComponent("fonts/\(parts[1])/\(parts[2])")
            guard let data = try? Data(contentsOf: file) else { return (204, "application/x-protobuf", Data()) }
            return (200, "application/x-protobuf", data)
        case "sprites" where parts.count == 2:
            // Retina sprites serve every pixel ratio.
            let name = parts[1].replacingOccurrences(of: "@2x", with: "")
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            guard isSafeSegment(parts[1]), isSafeSegment(base) else { return (404, "text/plain", Data()) }
            let file = AppPaths.mapAssets.appendingPathComponent("sprites/v4/\(base)@2x.\(ext)")
            guard let data = try? Data(contentsOf: file) else { return (404, "text/plain", Data()) }
            return (200, ext == "json" ? "application/json" : "image/png", data)
        default:
            return (404, "text/plain", Data())
        }
    }

    /// Whether a request's path segment (percent-decoded) can name a file: not empty, `.` or `..`,
    /// and without `/` or NUL, so it can't climb out of the folder it's looked up in.
    nonisolated static func isSafeSegment(_ segment: String) -> Bool {
        !segment.isEmpty && segment != "." && segment != ".." && !segment.contains("/") && !segment.contains("\u{0}")
    }
}
