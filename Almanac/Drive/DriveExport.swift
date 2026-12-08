import Foundation

// MARK: - Items

/// A model, Library item or map on one side of a drive, as one row with a checkbox.
struct DriveItem: Identifiable, Equatable, Sendable {
    enum Group: String, CaseIterable, Sendable {
        case models, library, maps

        var title: String {
            switch self {
            case .models: "Models"
            case .library: "Library"
            case .maps: "Maps"
            }
        }
    }

    /// The catalog id of the model, Library item or map.
    var id: String
    var group: Group
    var title: String
    var detail: String?
    var files: [DriveFile]
    /// Installing: already on this Mac, so there's nothing to copy.
    var installed = false
    /// Installing: why this Mac can't use it (a model too big for its memory).
    var unavailable: String?

    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    var selectable: Bool { !installed && unavailable == nil }
}

/// One file to copy.
struct DriveFile: Equatable, Sendable {
    /// Where it sits in the drive's `Almanac Library` folder.
    var drivePath: String
    /// What's read: the file on this Mac when making a drive, the file on the drive when installing.
    var source: URL
    /// Installing only: where it goes on this Mac, worked out from the catalog (`DriveLayout`).
    var destination: URL?
    var bytes: Int64
    var kind: DriveManifest.Kind
    var itemID: String
    /// Hashes the copy must match: the catalog's pin, and when installing, the manifest's.
    var expectedSHA256: [String] = []
    /// Library files: where Kiwix published it.
    var librarySource: DriveManifest.Source?
}

enum DriveSelection {
    /// The files of `items`, each once: map packs share their fonts and sprites.
    static func files(of items: [DriveItem]) -> [DriveFile] {
        var seen: Set<String> = []
        return items.flatMap(\.files).filter { seen.insert(DrivePath.caseInsensitiveKey($0.drivePath)).inserted }
    }

    static func bytes(of items: [DriveItem]) -> Int64 {
        files(of: items).reduce(0) { $0 + $1.bytes }
    }
}

// MARK: - What this Mac has

/// What a drive can carry from this Mac: models that are installed and complete, catalog Library
/// files and map packs, with the fonts and sprites the packs need. Never My files, chats, memory
/// or preferences, and never a file a download is still writing (those are in `downloads/`).
enum DriveInventory {
    static func installed(catalog: Catalog, root: URL) -> [DriveItem] {
        models(catalog: catalog, root: root) + library(catalog: catalog, root: root) + maps(catalog: catalog, root: root)
    }

    private static func models(catalog: Catalog, root: URL) -> [DriveItem] {
        let models = root.appendingPathComponent("models", isDirectory: true)
        return catalog.models.compactMap { model in
            let dir = models.appendingPathComponent(DriveLayout.modelFolder(model), isDirectory: true)
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(".ready").path),
                model.missingFiles(in: dir).isEmpty
            else { return nil }
            let files = model.files.map { file in
                let url = dir.appendingPathComponent(file.path).resolvingSymlinksInPath()
                return DriveFile(
                    drivePath: DriveLayout.drivePath(model: model, file: file), source: url, bytes: file.bytes ?? size(url),
                    kind: .model, itemID: model.id, expectedSHA256: [file.sha256].compactMap { $0 })
            }
            return DriveItem(id: model.id, group: .models, title: model.name, detail: model.blurb, files: files)
        }
    }

    private static func library(catalog: Catalog, root: URL) -> [DriveItem] {
        let folder = root.appendingPathComponent("library", isDirectory: true)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { KiwixURLPolicy.isAllowedFileName($0) }.sorted()
        let sources = LibrarySourceStore.load(library: folder)
        var taken: Set<String> = []
        var items: [DriveItem] = []
        for item in catalog.library where item.source == "kiwix" {
            let mine = names.filter { name in !taken.contains(name) && item.editions.contains { name.hasPrefix($0.filePrefix) } }
            guard !mine.isEmpty else { continue }
            taken.formUnion(mine)
            let files = mine.map { name in
                let url = folder.appendingPathComponent(name).resolvingSymlinksInPath()
                let source = sources[name].map { DriveManifest.Source(url: $0.url, sha256: $0.sha256, bytes: $0.bytes) }
                return DriveFile(
                    drivePath: DriveLayout.drivePath(libraryFile: name), source: url, bytes: size(url), kind: .library, itemID: item.id,
                    librarySource: source)
            }
            items.append(DriveItem(id: item.id, group: .library, title: title(of: item), detail: detail(of: item, files: mine), files: files))
        }
        return items
    }

    private static func maps(catalog: Catalog, root: URL) -> [DriveItem] {
        let folder = root.appendingPathComponent("maps", isDirectory: true)
        let assets = folder.appendingPathComponent("assets", isDirectory: true)
        return catalog.library.compactMap { item in
            guard item.source == "pmtiles", let map = item.map else { return nil }
            let pack = folder.appendingPathComponent("\(item.id).pmtiles").resolvingSymlinksInPath()
            guard (try? DriveFileCheck.fileMode(pack)) == S_IFREG else { return nil }
            var files = [
                DriveFile(
                    drivePath: DriveLayout.drivePath(mapID: item.id), source: pack, bytes: size(pack), kind: .map, itemID: item.id,
                    expectedSHA256: [map.sha256].compactMap { $0 })
            ]
            for asset in MapLibrary.assetsNeeded(by: map, in: catalog.mapAssets) {
                let url = assets.appendingPathComponent(asset.path).resolvingSymlinksInPath()
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                files.append(
                    DriveFile(
                        drivePath: DriveLayout.drivePath(mapAsset: asset), source: url, bytes: asset.bytes ?? size(url), kind: .mapAsset,
                        itemID: DriveManifest.mapAssetsID, expectedSHA256: [asset.sha256].compactMap { $0 }))
            }
            return DriveItem(id: item.id, group: .maps, title: item.name, detail: MapRegions.detail(of: item), files: files)
        }
    }

    /// "Wikipedia (Deutsch)" for a Wikipedia, else the item's name.
    static func title(of item: CatalogLibraryItem) -> String {
        item.isWikipedia ? "Wikipedia (\(LanguageName.native(item.wikipediaLanguage)))" : item.name
    }

    /// A Wikipedia's edition ("Text only"), else what the item is for.
    static func detail(of item: CatalogLibraryItem, files: [String]) -> String? {
        guard item.isWikipedia else { return item.description }
        let labels = ["mini": "Summaries", "text": "Text only", "images": "With images"]
        for (key, variant) in item.chooseOne ?? [:] where files.contains(where: { $0.hasPrefix(variant.filePrefix) }) {
            return labels[key] ?? variant.label
        }
        if let test = item.testVariant, files.contains(where: { $0.hasPrefix(test.filePrefix) }) { return "Top 100 articles" }
        return nil
    }

    static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

// MARK: - Progress kept on the drive

/// `Almanac Library/.copy-state.json`: the files already copied and checked, saved after each
/// one, so making the drive again (after a cancel, or the drive being pulled out) skips them.
/// The manifest is only written once everything is there. Nothing installs from this file.
struct DriveCopyState: Codable, Equatable, Sendable {
    static let fileName = ".copy-state.json"

    var appVersion: String
    var appBuild: String
    var files: [DriveManifest.Entry]
    var diskImage: DriveManifest.DiskImage?

    static func load(_ url: URL) -> DriveCopyState? {
        guard (try? DriveFileCheck.fileMode(url)) == S_IFREG, DriveInventory.size(url) <= Int64(DriveManifest.maxBytes),
            let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(DriveCopyState.self, from: data)
    }

    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try DriveFiles.writeDurably(try encoder.encode(self), to: url)
    }
}

enum DriveFiles {
    /// Writes `data` next to `url`, flushes it to the disk and renames it into place, so a pulled
    /// drive leaves either the old file or the new one, never half of one.
    static func writeDurably(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).partial")
        try? fm.removeItem(at: temp)
        guard fm.createFile(atPath: temp.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: temp)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        if (try? DriveFileCheck.fileMode(url)) != nil { try fm.removeItem(at: url) }
        try fm.moveItem(at: temp, to: url)
    }
}

// MARK: - Space

/// Whether the chosen things fit: "Needs 12.3 GB. The drive has 40.0 GB free."
struct DriveSpace: Equatable, Sendable {
    /// Room kept for the manifest, the file system's own needs and rounding.
    static let headroom: Int64 = 100_000_000

    var needed: Int64
    var free: Int64
    /// What must stay free after the copy.
    var reserve: Int64 = headroom

    var fits: Bool { needed + reserve <= free }

    /// For making a drive: what's still to copy (a file already there, or part of it, counts for
    /// what's there), plus the installer image, against the drive's free space and what removing
    /// files from an earlier drive that weren't chosen this time gives back.
    static func forExport(files: [DriveFile], onDrive: DriveExisting, freeBytes: Int64, diskImageBytes: Int64) -> DriveSpace {
        let chosen = Set(files.map { DrivePath.caseInsensitiveKey($0.drivePath) })
        var needed = diskImageBytes
        for file in files {
            let key = DrivePath.caseInsensitiveKey(file.drivePath)
            let there = onDrive.complete[key]?.bytes == file.bytes ? file.bytes : min(file.bytes, onDrive.partialBytes[key] ?? 0)
            needed += max(0, file.bytes - there)
        }
        let reclaimable = onDrive.complete.filter { !chosen.contains($0.key) }.reduce(Int64(0)) { $0 + $1.value.bytes }
        return DriveSpace(needed: max(0, needed), free: max(0, freeBytes) + reclaimable)
    }

    func sentence(place: String) -> String {
        "Needs \(Format.bytes(needed)). \(place) has \(Format.bytes(max(0, free))) free."
    }
}

/// What an earlier run left on a drive, by `DrivePath.caseInsensitiveKey`.
struct DriveExisting: Equatable, Sendable {
    var complete: [String: DriveManifest.Entry] = [:]
    var partialBytes: [String: Int64] = [:]
    var diskImage: DriveManifest.DiskImage?
    var appVersion: String?
    var appBuild: String?

    /// Reads the progress file and an earlier manifest from `libraryFolder`. Only entries whose
    /// file is still there at the recorded size count, and only safe paths are looked at.
    static func read(libraryFolder: URL) -> DriveExisting {
        var out = DriveExisting()
        var entries: [DriveManifest.Entry] = []
        if let data = try? Data(contentsOf: libraryFolder.appendingPathComponent(DriveManifest.fileName)),
            let manifest = try? DriveManifest.decode(data)
        {
            entries += manifest.files
            out.diskImage = manifest.diskImage
            out.appVersion = manifest.appVersion
            out.appBuild = manifest.appBuild
        }
        if let state = DriveCopyState.load(libraryFolder.appendingPathComponent(DriveCopyState.fileName)) {
            entries += state.files
            out.diskImage = state.diskImage ?? out.diskImage
            out.appVersion = state.appVersion
            out.appBuild = state.appBuild
        }
        for entry in entries {
            guard let parts = DrivePath.components(entry.path) else { continue }
            let key = DrivePath.caseInsensitiveKey(entry.path)
            if let file = try? DriveFileCheck.regularFile(at: parts, under: libraryFolder), file.bytes == entry.bytes {
                out.complete[key] = entry
            } else {
                var partial = parts
                partial[partial.count - 1] += ".partial"
                if let file = try? DriveFileCheck.regularFile(at: partial, under: libraryFolder) { out.partialBytes[key] = file.bytes }
            }
        }
        return out
    }

    /// Partial files of the chosen files, which aren't in the progress file until they're done.
    mutating func notePartials(of files: [DriveFile], libraryFolder: URL) {
        for file in files {
            let key = DrivePath.caseInsensitiveKey(file.drivePath)
            guard complete[key] == nil, var parts = DrivePath.components(file.drivePath) else { continue }
            parts[parts.count - 1] += ".partial"
            if let found = try? DriveFileCheck.regularFile(at: parts, under: libraryFolder) { partialBytes[key] = found.bytes }
        }
    }
}

// MARK: - Making a drive

struct DriveCopyProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case copying
        /// Proving files a copy that stopped had started.
        case checking
        case diskImage
        case finishing
    }

    var phase: Phase
    var item: String
    var doneBytes: Int64
    var totalBytes: Int64

    var fraction: Double { totalBytes > 0 ? min(1, Double(doneBytes) / Double(totalBytes)) : 0 }
}

struct DriveExportResult: Equatable, Sendable {
    /// The `Almanac Drive` folder.
    var folder: URL
    var diskImageSHA256: String?
    /// Plain words when the installer image couldn't be made. The Library is on the drive anyway.
    var diskImageProblem: String?
    var copiedFiles: Int
    var skippedFiles: Int

    /// Everything is there, the installer included.
    var isComplete: Bool { diskImageSHA256 != nil }
}

enum DriveExportError: Error, Equatable {
    /// A file on this Mac doesn't match the catalog's hash for it.
    case damagedOnMac(String)

    var message: String {
        switch self {
        case .damagedOnMac(let title):
            "\(title) on this Mac didn't match its check, so it can't be copied. Remove it in Settings and download it again, or leave it out."
        }
    }
}

/// Makes an Almanac drive in `target` (a drive, or a folder on one): `Almanac Drive/` with the
/// installer image, `READ ME.txt` and `Almanac Library/` with the chosen files and, last, the
/// manifest. Running it again on the same drive skips what's already there and carries on with
/// a file that was partly copied.
struct DriveExporter: Sendable {
    var target: URL
    var appBundle: URL
    var appVersion: String
    var appBuild: String
    var diskImage: DriveDiskImage
    /// Where the installer image is made before it's copied to the drive (this Mac's temporary folder).
    var workFolder: URL
    var now: @Sendable () -> Date = { Date() }

    var driveFolder: URL { target.appendingPathComponent(DriveLocator.driveFolderName, isDirectory: true) }
    var libraryFolder: URL { driveFolder.appendingPathComponent(DriveLocator.libraryFolderName, isDirectory: true) }

    func run(items: [DriveItem], progress: @escaping @Sendable (DriveCopyProgress) -> Void) async throws -> DriveExportResult {
        let fm = FileManager.default
        for folder in [driveFolder, libraryFolder] {
            if (try? DriveFileCheck.fileMode(folder)) == nil { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
            try DriveFileCheck.requireFolder(folder)
        }
        let files = DriveSelection.files(of: items)
        let titles = Dictionary(items.flatMap { item in item.files.map { ($0.drivePath, item.title) } }, uniquingKeysWith: { a, _ in a })
        var existing = DriveExisting.read(libraryFolder: libraryFolder)
        let manifestURL = libraryFolder.appendingPathComponent(DriveManifest.fileName)
        let stateURL = libraryFolder.appendingPathComponent(DriveCopyState.fileName)
        // From here until the end, the drive isn't finished, so it must not be offered for install.
        if (try? DriveFileCheck.fileMode(manifestURL)) != nil { try fm.removeItem(at: manifestURL) }

        // Files from an earlier drive that weren't chosen this time go, freeing their space.
        let chosen = Set(files.map { DrivePath.caseInsensitiveKey($0.drivePath) })
        for (key, entry) in existing.complete where !chosen.contains(key) {
            guard let parts = DrivePath.components(entry.path),
                let file = try? DriveFileCheck.regularFile(at: parts, under: libraryFolder)
            else { continue }
            try? fm.removeItem(at: file.url)
            existing.complete[key] = nil
        }
        let sameApp = existing.appVersion == appVersion && existing.appBuild == appBuild
        var state = DriveCopyState(
            appVersion: appVersion, appBuild: appBuild, files: Array(existing.complete.values).sorted { $0.path < $1.path },
            diskImage: sameApp ? existing.diskImage : nil)
        try state.save(to: stateURL)

        let total = files.reduce(Int64(0)) { $0 + $1.bytes }
        var done: Int64 = 0
        var copied = 0
        var skipped = 0
        for file in files {
            try Task.checkCancellation()
            let key = DrivePath.caseInsensitiveKey(file.drivePath)
            let title = titles[file.drivePath] ?? file.drivePath
            if let entry = existing.complete[key], entry.bytes == file.bytes,
                file.expectedSHA256.allSatisfy({ $0.lowercased() == entry.sha256 })
            {
                done += file.bytes
                skipped += 1
                progress(DriveCopyProgress(phase: .copying, item: title, doneBytes: done, totalBytes: total))
                continue
            }
            guard let parts = DrivePath.components(file.drivePath) else { continue }
            let destination = parts.reduce(libraryFolder) { $0.appendingPathComponent($1) }
            let base = done
            let result: VerifiedCopy.Result
            do {
                result = try await VerifiedCopy.copy(
                    from: file.source, to: destination, expectedBytes: file.bytes, sha256: file.expectedSHA256
                ) { step in
                    switch step {
                    case .checking:
                        progress(DriveCopyProgress(phase: .checking, item: title, doneBytes: base, totalBytes: total))
                    case .copied(let bytes):
                        progress(DriveCopyProgress(phase: .copying, item: title, doneBytes: base + bytes, totalBytes: total))
                    }
                }
            } catch is VerifiedCopy.Failure {
                throw DriveExportError.damagedOnMac(title)
            }
            let entry = DriveManifest.Entry(
                path: file.drivePath, bytes: result.bytes, sha256: result.sha256, kind: file.kind, itemID: file.itemID,
                source: file.librarySource.flatMap { $0.sha256.lowercased() == result.sha256 ? $0 : nil })
            state.files.removeAll { DrivePath.caseInsensitiveKey($0.path) == key }
            state.files.append(entry)
            try state.save(to: stateURL)
            done = base + file.bytes
            copied += 1
        }

        // The installer: reused when an earlier run of this same version made it.
        progress(DriveCopyProgress(phase: .diskImage, item: DriveDiskImage.fileName, doneBytes: done, totalBytes: total))
        var imageProblem: String?
        let imageURL = driveFolder.appendingPathComponent(DriveDiskImage.fileName)
        let kept = state.diskImage.map { (try? DriveFileCheck.fileMode(imageURL)) == S_IFREG && DriveInventory.size(imageURL) == $0.bytes }
        if kept != true {
            state.diskImage = nil
            defer { try? fm.removeItem(at: workFolder) }
            var built: URL?
            do {
                built = try await diskImage.build(app: appBundle, in: workFolder)
            } catch {
                // Making the image failed: the Library is still worth having, so carry on and say so.
                if Task.isCancelled || DriveError.isCancellation(error) { throw error }
                imageProblem = DriveDiskImage.Failure.imageFailed("").message
            }
            if let built {
                // Writing it to the drive failing means the drive is likely gone, so that stops the copy.
                let result = try await VerifiedCopy.copy(from: built, to: imageURL)
                state.diskImage = DriveManifest.DiskImage(path: DriveDiskImage.fileName, bytes: result.bytes, sha256: result.sha256)
                try state.save(to: stateURL)
            }
        }

        try Task.checkCancellation()
        progress(DriveCopyProgress(phase: .finishing, item: "", doneBytes: done, totalBytes: total))
        let created = now()
        let readMe = DriveReadMe.text(diskImageSHA256: state.diskImage?.sha256, appVersion: appVersion, created: created)
        try DriveFiles.writeDurably(Data(readMe.utf8), to: driveFolder.appendingPathComponent(DriveLocator.readMeName))
        let manifest = DriveManifest(
            schema: DriveManifest.currentSchema, appVersion: appVersion, appBuild: appBuild, minimumMacOS: "14.0", architecture: "arm64",
            created: created, diskImage: state.diskImage, files: state.files.sorted { $0.path < $1.path })
        try DriveFiles.writeDurably(try DriveManifest.encode(manifest), to: manifestURL)
        try? fm.removeItem(at: stateURL)
        return DriveExportResult(
            folder: driveFolder, diskImageSHA256: state.diskImage?.sha256, diskImageProblem: imageProblem, copiedFiles: copied,
            skippedFiles: skipped)
    }
}

// MARK: - READ ME

/// `Almanac Drive/READ ME.txt`: plain text anyone can open on any computer.
enum DriveReadMe {
    static func text(diskImageSHA256: String?, appVersion: String, created: Date) -> String {
        let date = created.formatted(.dateTime.year().month(.wide).day())
        let image =
            diskImageSHA256.map { "SHA-256 of Install Almanac.dmg: \($0)" }
            ?? "This drive has no installer yet. Make the drive again on the other Mac to add it."
        return """
            Almanac drive

            This drive holds Almanac, a Mac app that answers questions from a Library of saved \
            articles, guides and maps, and a copy of that Library. Installing from it needs no internet.

            What you need
            - A Mac with Apple silicon (M1 or later) and macOS 14 or later.
            - At least 16 GB of memory.
            - A Mac that has been set up before. A brand-new Mac needs the internet once to finish setting up.

            To install
            1. Open "Install Almanac.dmg" in the "Almanac Drive" folder on this drive.
            2. Drag Almanac to Applications.
            3. Open Almanac from Applications.
            4. Choose "Install from this drive". If Almanac is already set up, it's in Settings, Library, Install from a drive.

            Almanac checks every file as it copies, so a damaged copy is never used. The check \
            finds damage, not tampering, so only install from a drive you trust.

            Keep this drive formatted as it is (exFAT or APFS). FAT32 can't hold files of 4 GB or more.

            \(image)
            Made by Almanac \(appVersion) on \(date).

            """
    }
}
