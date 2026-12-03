import Foundation

/// "Get maps for your area" on the Map page before any map is on this Mac: the packs onboarding's
/// recommended Library gets (the world map, then the region `ContentSuggestion.mapRegion` picks
/// from the Mac's time zone and region), one after the other, and where that download stands.
/// Pure; `MapEmptyState` shows it.
@MainActor
enum MapStarter {
    /// The packs to get, world first; nil when this Mac's settings don't point at a region (the
    /// suggestion fell back to the world map), so there's no area to get maps for.
    static func packs(in catalog: Catalog, region: CatalogLibraryItem?) -> [CatalogLibraryItem]? {
        guard let region, region.source == "pmtiles", region.map?.region != nil, region.map?.overview != true else {
            return nil
        }
        return [ContentSuggestion.worldMap(in: catalog), region].compactMap { $0 }
    }

    /// What getting them downloads: their sizes, less the ones on this Mac.
    static func bytes(of packs: [CatalogLibraryItem], installed: (CatalogLibraryItem) -> Bool) -> Int64 {
        packs.filter { !installed($0) }.reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) }
    }

    /// Under the button: "World map and Southern Ontario · 1.2 GB".
    static func summary(of packs: [CatalogLibraryItem], bytes: Int64) -> String {
        RecommendedLibrary.list(packs.map(\.name)) + (bytes > 0 ? " · \(Format.bytes(bytes))" : "")
    }

    /// In its place, with the button off, when they don't fit on this Mac.
    static func spaceNote(bytes: Int64, freeBytes: Int64) -> String? {
        guard bytes > freeBytes else { return nil }
        return "These maps need \(Format.bytes(bytes)). This Mac has \(Format.bytes(max(0, freeBytes))) free."
    }

    /// Where the map first opens for a region, before it's been moved: the centre of the box the
    /// pack was cut to, zoomed to show all of it (as the map does for a region pack of its own),
    /// so the world map alone already opens on the right place.
    static func startView(for region: CatalogLibraryItem) -> (lon: Double, lat: Double, zoom: Double)? {
        guard let b = region.map?.recipe?.bbox, b.count == 4, b[0] < b[2], b[1] < b[3] else { return nil }
        let span = max(b[2] - b[0], b[3] - b[1])
        return ((b[0] + b[2]) / 2, (b[1] + b[3]) / 2, max(3, min(11, log2(360 / span) + 0.6)))
    }

    /// Where the empty state stands.
    enum Phase: Equatable {
        /// Nothing on its way: offer the button.
        case start
        /// Waiting its turn behind another download (`LibraryQueue`).
        case queued
        /// Downloading or paused: one progress over every map pack on its way.
        case downloading(DownloadManager.Summary)
        /// A pack stopped and nothing else is going: Retry.
        case failed(DownloadManager.Summary)

        /// Which of the four it is, without the progress, for animating between them.
        var step: Int {
            switch self {
            case .start: 0
            case .queued: 1
            case .downloading: 2
            case .failed: 3
            }
        }
    }

    /// Every map pack counts, however it was started (here, onboarding or Settings), so the button
    /// never starts a second download beside one already going.
    /// - Parameters:
    ///   - items: every download (`DownloadActivity.items`).
    ///   - queued: catalog ids waiting in the download queue (`AppPreferences.pendingLibrary`).
    ///   - mapIDs: the catalog's map packs.
    static func phase(items: [ItemDownload], queued: [String], mapIDs: Set<String>, timeLeft: String?) -> Phase {
        let maps = items.filter { mapIDs.contains($0.id) && $0.state != .done }
        if let summary = DownloadActivity.summary(maps, timeLeft: timeLeft) {
            return summary.failed ? .failed(summary) : .downloading(summary)
        }
        return queued.contains(where: mapIDs.contains) ? .queued : .start
    }
}
