import Foundation

/// The folders a drive installs into, under a data root (`AppPaths.root`, or a test folder).
struct DriveImportPaths: Sendable {
    var root: URL

    var models: URL { root.appendingPathComponent("models", isDirectory: true) }
    var library: URL { root.appendingPathComponent("library", isDirectory: true) }
    var maps: URL { root.appendingPathComponent("maps", isDirectory: true) }
    var mapAssets: URL { maps.appendingPathComponent("assets", isDirectory: true) }
    /// Partial copies wait here, out of the folders the app reads, until they're checked.
    var staging: URL { root.appendingPathComponent("downloads", isDirectory: true).appendingPathComponent("from-drive", isDirectory: true) }

    func url(_ components: [String]) -> URL { components.reduce(root) { $0.appendingPathComponent($1) } }
}

/// What a drive offers this Mac.
struct DriveOffer: Equatable, Sendable {
    var libraryFolder: URL
    var manifest: DriveManifest
    /// Most useful first: the model for this Mac, then the Library and maps by the catalog's rank.
    var items: [DriveItem]
    /// The model to pick by default: this Mac's recommended model when the drive has it, else
    /// the largest one that fits.
    var preferredModelID: String?
    /// Files on the drive this Almanac doesn't use or won't accept (unknown, misplaced, damaged).
    var ignoredFiles: Int
}

// MARK: - Reading a drive

/// Reads an Almanac drive, which is untrusted: the manifest is capped and checked
/// (`DriveManifest.decode`), every file must be where its kind and catalog item say
/// (`DriveLayout`), a real file (no symbolic links on the way) inside the drive's Library
/// folder, exactly the size listed, and, for models and maps, listed with the catalog's own
/// SHA-256. Destinations come from the catalog. Nothing on the drive is ever opened by anything
/// but the copy, and files the manifest doesn't list are never looked at.
enum DriveImportPlanner {
    /// Installing never leaves less than this free, whatever is chosen.
    static let keepFree: Int64 = 5 * RecommendedLibrary.gigabyte

    static func offer(libraryFolder: URL, catalog: Catalog, paths: DriveImportPaths, physicalBytes: UInt64) throws -> DriveOffer {
        let manifestFile: (url: URL, bytes: Int64)
        do {
            manifestFile = try DriveFileCheck.regularFile(at: [DriveManifest.fileName], under: libraryFolder)
        } catch {
            throw DriveManifestError.unreadable
        }
        guard manifestFile.bytes <= Int64(DriveManifest.maxBytes) else { throw DriveManifestError.tooLarge }
        let manifest = try DriveManifest.decode(try Data(contentsOf: manifestFile.url))

        var ignored = 0
        var accepted: [DriveFile] = []
        for entry in manifest.files {
            guard case .success(let target) = DriveLayout.target(for: entry, catalog: catalog),
                let parts = DrivePath.components(entry.path),
                let found = try? DriveFileCheck.regularFile(at: parts, under: libraryFolder), found.bytes == entry.bytes
            else {
                ignored += 1
                continue
            }
            let name = target.destination.last ?? ""
            let source = entry.source.flatMap { source -> DriveManifest.Source? in
                let candidate = LibrarySource(url: source.url, sha256: source.sha256, bytes: source.bytes)
                guard entry.kind == .library, candidate.isValid(forFile: name), source.sha256.lowercased() == entry.sha256.lowercased()
                else { return nil }
                return source
            }
            accepted.append(
                DriveFile(
                    drivePath: entry.path, source: found.url, destination: paths.url(target.destination), bytes: entry.bytes,
                    kind: entry.kind, itemID: target.itemID, expectedSHA256: [entry.sha256] + [target.pinnedSHA256].compactMap { $0 },
                    librarySource: source))
        }

        var items: [DriveItem] = []
        items += models(accepted, catalog: catalog, paths: paths, physicalBytes: physicalBytes, ignored: &ignored)
        items += library(accepted, catalog: catalog, paths: paths)
        items += maps(accepted, catalog: catalog, paths: paths)

        let usable = Set(items.filter { $0.group == .models && $0.unavailable == nil }.map(\.id))
        let preferred = DriveOnboarding.preferredModel(catalog: catalog, physicalBytes: physicalBytes, among: usable)
        items = order(items, catalog: catalog, preferredModelID: preferred?.id)
        return DriveOffer(libraryFolder: libraryFolder, manifest: manifest, items: items, preferredModelID: preferred?.id, ignoredFiles: ignored)
    }

    /// Models whose every catalog file is on the drive.
    private static func models(
        _ files: [DriveFile], catalog: Catalog, paths: DriveImportPaths, physicalBytes: UInt64, ignored: inout Int
    ) -> [DriveItem] {
        catalog.models.compactMap { model in
            let mine = files.filter { $0.kind == .model && $0.itemID == model.id }
            guard !mine.isEmpty else { return nil }
            let have = Set(mine.map(\.drivePath))
            guard model.files.allSatisfy({ have.contains(DriveLayout.drivePath(model: model, file: $0)) }) else {
                ignored += mine.count
                return nil
            }
            let dir = paths.models.appendingPathComponent(DriveLayout.modelFolder(model), isDirectory: true)
            let missing = Set(model.missingFiles(in: dir).map { DriveLayout.drivePath(model: model, file: $0) })
            let installed = FileManager.default.fileExists(atPath: dir.appendingPathComponent(".ready").path) && missing.isEmpty
            let fit = ModelFit(model, physicalBytes: physicalBytes)
            return DriveItem(
                id: model.id, group: .models, title: model.name, detail: model.blurb,
                files: installed ? [] : mine.filter { missing.contains($0.drivePath) }, installed: installed,
                unavailable: fit.fits ? nil : fit.message)
        }
    }

    /// Library files, by catalog item. A file counts as on this Mac when an edition of the same
    /// Kiwix name and flavour is (any date: Update brings newer ones), and for a Wikipedia when any
    /// of its editions is, and an earlier edition when the current one is.
    private static func library(_ files: [DriveFile], catalog: Catalog, paths: DriveImportPaths) -> [DriveItem] {
        let onMac = ((try? FileManager.default.contentsOfDirectory(atPath: paths.library.path)) ?? []).filter { $0.hasSuffix(".zim") }
        func has(_ variant: CatalogZimVariant) -> Bool { onMac.contains { $0.hasPrefix(variant.filePrefix) } }
        return catalog.library.compactMap { item in
            let mine = files.filter { $0.kind == .library && $0.itemID == item.id }
            guard !mine.isEmpty else { return nil }
            let names = mine.map { $0.destination?.lastPathComponent ?? "" }
            let needed = mine.filter { file in
                let name = file.destination?.lastPathComponent ?? ""
                guard let edition = item.editions.filter({ name.hasPrefix($0.filePrefix) }).max(by: { $0.filePrefix.count < $1.filePrefix.count })
                else { return false }
                if has(edition) { return false }
                if item.isWikipedia, item.variants.contains(where: has) { return false }
                if item.earlier?.contains(edition) == true, item.variants.contains(where: has) { return false }
                return true
            }
            return DriveItem(
                id: item.id, group: .library, title: DriveInventory.title(of: item), detail: DriveInventory.detail(of: item, files: names),
                files: needed, installed: needed.isEmpty)
        }
    }

    /// Map packs, each with the fonts and sprites it needs that this Mac doesn't have yet.
    private static func maps(_ files: [DriveFile], catalog: Catalog, paths: DriveImportPaths) -> [DriveItem] {
        let assets = files.filter { $0.kind == .mapAsset }
        return catalog.library.compactMap { item in
            guard let map = item.map, let pack = files.first(where: { $0.kind == .map && $0.itemID == item.id }) else { return nil }
            let installed = FileManager.default.fileExists(atPath: paths.maps.appendingPathComponent("\(item.id).pmtiles").path)
            let needed = MapLibrary.assetsNeeded(by: map, in: catalog.mapAssets).compactMap { asset -> DriveFile? in
                guard let file = assets.first(where: { $0.drivePath == DriveLayout.drivePath(mapAsset: asset) }), let destination = file.destination,
                    DriveInventory.size(destination) != file.bytes
                else { return nil }
                return file
            }
            return DriveItem(
                id: item.id, group: .maps, title: item.name, detail: MapRegions.detail(of: item), files: installed ? [] : [pack] + needed,
                installed: installed)
        }
    }

    /// The preferred model first, then other models, then Library items and maps by the catalog's
    /// recommended rank, then the rest smallest first.
    private static func order(_ items: [DriveItem], catalog: Catalog, preferredModelID: String?) -> [DriveItem] {
        func key(_ item: DriveItem) -> (Int, Int, Int, Int64, String) {
            switch item.group {
            case .models:
                return (0, item.id == preferredModelID ? 0 : 1, 0, -item.bytes, item.id)
            case .library, .maps:
                if let rank = catalog.library.first(where: { $0.id == item.id })?.recommended {
                    let tier = RecommendedTier.allCases.firstIndex(of: rank.tier) ?? 0
                    return (1, tier, rank.order, item.bytes, item.id)
                }
                return (2, 0, 0, item.bytes, item.id)
            }
        }
        return items.sorted { key($0) < key($1) }
    }

    /// What's checked at first: the preferred model when it fits on this Mac at all, then, in
    /// order, everything else that fits in the recommended Library's room (half the free space,
    /// leaving 50 GB). Items already here or that this Mac can't use are never checked.
    static func defaultSelection(_ offer: DriveOffer, freeBytes: Int64) -> Set<String> {
        let hardLimit = freeBytes - keepFree
        let room = RecommendedLibrary.room(freeBytes: freeBytes)
        var chosen: [DriveItem] = []
        for item in offer.items where item.selectable {
            let extra = DriveSelection.bytes(of: chosen + [item]) - DriveSelection.bytes(of: chosen)
            let total = DriveSelection.bytes(of: chosen) + extra
            if item.group == .models {
                if item.id == offer.preferredModelID, total <= hardLimit { chosen.append(item) }
            } else if total <= room {
                chosen.append(item)
            }
        }
        return Set(chosen.map(\.id))
    }

    /// Whether `items` fit on this Mac without leaving less than `keepFree`.
    static func space(for items: [DriveItem], freeBytes: Int64) -> DriveSpace {
        DriveSpace(needed: DriveSelection.bytes(of: items), free: max(0, freeBytes), reserve: keepFree)
    }
}

// MARK: - Installing

struct DriveImportResult: Equatable, Sendable {
    struct Failure: Equatable, Sendable {
        var title: String
        var reason: String
    }

    var installed: [String] = []
    var failed: [Failure] = []
}

/// Copies the chosen items from a drive into this Mac's data folder: each file through a partial
/// copy in `downloads/from-drive`, checked against the manifest and the catalog's pin as it's
/// copied, then renamed into place. An item whose file doesn't check out is left out (its other
/// files stay staged or installed but unused, as a stopped download's do); a drive that's pulled
/// out stops everything, and running it again carries on where it stopped.
struct DriveImporter: Sendable {
    var paths: DriveImportPaths
    var catalog: Catalog
    var libraryFolder: URL

    func run(
        items: [DriveItem], progress: @escaping @Sendable (DriveCopyProgress) -> Void,
        installed register: @escaping @Sendable (DriveItem) async -> Void
    ) async throws -> DriveImportResult {
        let chosen = items.filter(\.selectable)
        let total = DriveSelection.bytes(of: chosen)
        var done: Int64 = 0
        var copied: Set<String> = []
        var result = DriveImportResult()
        for item in chosen {
            var failure: String?
            for file in item.files {
                try Task.checkCancellation()
                let key = DrivePath.caseInsensitiveKey(file.drivePath)
                guard !copied.contains(key) else { continue }
                guard let destination = file.destination, let parts = DrivePath.components(file.drivePath) else {
                    failure = DriveError.describe(VerifiedCopy.Failure.notAFile, side: .fromDrive)
                    break
                }
                let base = done
                do {
                    // Checked again just before reading, in case the drive changed since it was listed.
                    let source = try DriveFileCheck.regularFile(at: parts, under: libraryFolder)
                    guard source.bytes == file.bytes else { throw VerifiedCopy.Failure.sizeMismatch }
                    var staged = parts
                    staged[staged.count - 1] += ".partial"
                    _ = try await VerifiedCopy.copy(
                        from: source.url, to: destination, partial: staged.reduce(paths.staging) { $0.appendingPathComponent($1) },
                        expectedBytes: file.bytes, sha256: file.expectedSHA256
                    ) { step in
                        switch step {
                        case .checking:
                            progress(DriveCopyProgress(phase: .checking, item: item.title, doneBytes: base, totalBytes: total))
                        case .copied(let bytes):
                            progress(DriveCopyProgress(phase: .copying, item: item.title, doneBytes: base + bytes, totalBytes: total))
                        }
                    }
                } catch let problem as VerifiedCopy.Failure {
                    failure = DriveError.describe(problem, side: .fromDrive)
                } catch is DriveFileCheck.Problem {
                    failure = DriveError.describe(VerifiedCopy.Failure.notAFile, side: .fromDrive)
                }
                if failure != nil { break }
                copied.insert(key)
                done = base + file.bytes
            }
            if failure == nil { failure = finish(item) }
            if let failure {
                result.failed.append(.init(title: item.title, reason: failure))
                continue
            }
            await register(item)
            result.installed.append(item.id)
        }
        try? FileManager.default.removeItem(at: paths.staging)
        return result
    }

    /// Marks a model installed once all its files are in place, and keeps a Library file's source.
    /// Returns why not, when it can't.
    private func finish(_ item: DriveItem) -> String? {
        switch item.group {
        case .models:
            guard let model = catalog.models.first(where: { $0.id == item.id }) else { return "Almanac doesn't know this model." }
            let dir = paths.models.appendingPathComponent(DriveLayout.modelFolder(model), isDirectory: true)
            guard model.missingFiles(in: dir).isEmpty else { return DriveError.describe(VerifiedCopy.Failure.damaged, side: .fromDrive) }
            do {
                try Data().write(to: dir.appendingPathComponent(".ready"))
            } catch {
                return DriveError.describe(error, side: .fromDrive)
            }
        case .library:
            for file in item.files {
                guard let source = file.librarySource, let name = file.destination?.lastPathComponent else { continue }
                LibrarySourceStore.remember(
                    LibrarySource(url: source.url, sha256: source.sha256, bytes: source.bytes), forFile: name, library: paths.library)
            }
        case .maps:
            break
        }
        return nil
    }
}

// MARK: - Onboarding from a drive

/// Onboarding after installing from a drive: no recommended Library to download and nothing
/// queued, straight into the app with a model from the drive.
enum DriveOnboarding {
    /// The model to use among `ids`: this Mac's recommended model when it's there, else the
    /// largest that fits this Mac's memory (`ModelFit`). Nil when none of them can run here.
    static func preferredModel(catalog: Catalog, physicalBytes: UInt64, among ids: Set<String>) -> CatalogModel? {
        let memoryGB = Int((Double(physicalBytes) / 1_073_741_824).rounded())
        let recommended = CatalogStore.recommendedModel(forMemoryGB: memoryGB, catalog: catalog)
        let fitting = catalog.models.filter { ids.contains($0.id) && ModelFit($0, physicalBytes: physicalBytes).fits }
        if let match = fitting.first(where: { $0.id == recommended.id }) { return match }
        return fitting.max { $0.bytes < $1.bytes }
    }

    struct Finish: Equatable, Sendable {
        /// The model to make active; nil keeps onboarding open so one can be chosen.
        var modelID: String?
        /// What's queued to download afterwards: always nothing.
        var downloads: [LibraryQueue.Entry]
    }

    static func finish(catalog: Catalog, physicalBytes: UInt64, installedModelIDs: Set<String>) -> Finish {
        Finish(modelID: preferredModel(catalog: catalog, physicalBytes: physicalBytes, among: installedModelIDs)?.id, downloads: [])
    }
}
