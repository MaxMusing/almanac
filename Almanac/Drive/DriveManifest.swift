import Darwin
import Foundation

/// What an Almanac drive holds: `Almanac Drive/Almanac Library/manifest.json`, written last by
/// the Mac that made the drive (`DriveExporter`), so a drive without one is never offered for
/// install. Everything in it is untrusted on the Mac that reads it: `decode` caps its size and
/// entry count and checks the schema, and `DriveLayout` decides where each file may go, from the
/// catalog, never from the manifest's paths. See docs/DEVELOPMENT.md › Almanac drives.
struct DriveManifest: Codable, Equatable, Sendable {
    /// Bump for any change an older Almanac would misread (a new kind, a new required field or a
    /// field whose meaning changes). Older apps refuse a newer schema with a plain message.
    static let currentSchema = 1
    static let fileName = "manifest.json"
    /// Manifests larger than this aren't read at all.
    static let maxBytes = 16 << 20
    static let maxEntries = 5_000
    /// No single file may claim to be larger (the biggest Library file is about 130 GB).
    static let maxFileBytes: Int64 = 256 * 1_000_000_000

    /// What a file is, which decides where it may be installed (`DriveLayout`).
    enum Kind: String, Codable, CaseIterable, Sendable {
        /// One file of a catalog model: `models/<model id>/<catalog file path>`.
        case model
        /// A Library file: `library/<file>.zim`.
        case library
        /// A map pack: `maps/<map id>.pmtiles`.
        case map
        /// A font or sprite the map packs share: `maps/assets/<catalog asset path>`.
        case mapAsset = "map-asset"
    }

    /// The Kiwix file a Library file was downloaded from and the SHA-256 Kiwix published for it.
    struct Source: Codable, Equatable, Sendable {
        var url: URL
        var sha256: String
        var bytes: Int64?
    }

    struct Entry: Codable, Equatable, Sendable {
        /// Relative to the `Almanac Library` folder, `/`-separated.
        var path: String
        var bytes: Int64
        /// Hashed while the file was copied to the drive.
        var sha256: String
        var kind: Kind
        /// The catalog model or Library item it belongs to (`map-assets` for shared map assets).
        var itemID: String
        /// Library files only.
        var source: Source?
    }

    struct DiskImage: Codable, Equatable, Sendable {
        /// Relative to the `Almanac Drive` folder.
        var path: String
        var bytes: Int64
        var sha256: String
    }

    var schema: Int
    var appVersion: String
    var appBuild: String
    var minimumMacOS: String
    var architecture: String
    var created: Date
    var diskImage: DiskImage?
    var files: [Entry]

    /// The item id map assets are listed under.
    static let mapAssetsID = "map-assets"

    static func encode(_ manifest: DriveManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(manifest)
    }

    /// Reads a manifest from a drive: refuses anything too large, unreadable, of a newer schema,
    /// with a kind this Almanac doesn't know, with too many files, with sizes out of range or with
    /// a path listed twice (ignoring case, as macOS disks usually do).
    static func decode(_ data: Data) throws -> DriveManifest {
        guard data.count <= maxBytes else { throw DriveManifestError.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // The schema first, so a newer drive says so instead of failing as unreadable.
        guard let header = try? decoder.decode(Header.self, from: data) else { throw DriveManifestError.unreadable }
        guard header.schema >= 1 else { throw DriveManifestError.unreadable }
        guard header.schema <= currentSchema else { throw DriveManifestError.newerSchema }
        if let unknown = header.files?.first(where: { Kind(rawValue: $0.kind) == nil }) {
            throw DriveManifestError.unknownKind(String(unknown.kind.prefix(40)))
        }
        guard (header.files?.count ?? 0) <= maxEntries else { throw DriveManifestError.tooManyFiles }
        let manifest: DriveManifest
        do {
            manifest = try decoder.decode(DriveManifest.self, from: data)
        } catch {
            throw DriveManifestError.unreadable
        }
        var seen: Set<String> = []
        for entry in manifest.files {
            guard entry.bytes >= 0, entry.bytes <= maxFileBytes else { throw DriveManifestError.badSize(entry.path) }
            guard seen.insert(DrivePath.caseInsensitiveKey(entry.path)).inserted else {
                throw DriveManifestError.duplicatePath(entry.path)
            }
        }
        return manifest
    }

    /// Just enough to check the schema and kinds before the full decode.
    private struct Header: Decodable {
        struct File: Decodable { var kind: String }
        var schema: Int
        var files: [File]?
    }
}

enum DriveManifestError: Error, Equatable {
    case tooLarge
    case unreadable
    case newerSchema
    case unknownKind(String)
    case tooManyFiles
    case badSize(String)
    case duplicatePath(String)

    var message: String {
        switch self {
        case .newerSchema: "This drive was made by a newer version of Almanac. Update Almanac on this Mac, then try again."
        default: "This drive's list of files is damaged, so Almanac won't install from it. Make the drive again on the other Mac."
        }
    }
}

// MARK: - Paths

/// Paths in a manifest, which come from the drive and are untrusted.
enum DrivePath {
    static let maxLength = 1_024

    /// The components of a safe relative path: not empty, not absolute, no `.`, `..` or empty
    /// components, no backslashes and no control characters (NUL included). Nil otherwise.
    static func components(_ path: String) -> [String]? {
        guard !path.isEmpty, path.utf8.count <= maxLength, !path.hasPrefix("/"), !path.hasPrefix("~") else { return nil }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\\"))
        guard path.unicodeScalars.allSatisfy({ !forbidden.contains($0) }) else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return parts
    }

    /// Two paths that name the same file on a case-insensitive, normalization-insensitive disk
    /// (APFS and exFAT as macOS formats them) have the same key.
    static func caseInsensitiveKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Files the drive's own file system or Finder leave around, never part of a Library.
    static func isClutter(_ name: String) -> Bool {
        name.hasPrefix("._") || name.hasPrefix(".Spotlight-")
            || [".DS_Store", ".fseventsd", ".Trashes", ".TemporaryItems", DriveCopyState.fileName].contains(name)
    }
}

// MARK: - Layout

/// Where each kind of file sits on a drive and on this Mac. A drive mirrors the data folder
/// (`models/`, `library/`, `maps/`), except that a model's folder is named by its id alone. On
/// the receiving Mac, the destination is worked out from the kind and the catalog, never taken
/// from the manifest, and a file is only accepted when its path on the drive is exactly where
/// its kind and catalog item say it belongs.
enum DriveLayout {
    /// A file a manifest entry may be installed as.
    struct Target: Equatable, Sendable {
        var kind: DriveManifest.Kind
        var itemID: String
        /// Under the data folder, e.g. `["models", "qwen3.5-9b@8b2b98c00a6b", "config.json"]`.
        var destination: [String]
        /// The catalog's SHA-256 for it (models, map packs, map assets), which the file must match
        /// whatever the manifest says.
        var pinnedSHA256: String?
        /// The catalog's size for it, when pinned.
        var pinnedBytes: Int64?
    }

    enum Refusal: Error, Equatable {
        /// The path isn't a safe relative path.
        case unsafePath
        /// Not a model, Library item, map or asset in this Almanac's catalog.
        case unknownItem
        /// The path isn't where a file of its kind and item belongs.
        case wrongPlace
        /// Its size or SHA-256 isn't the one the catalog pins.
        case notTheCatalogFile
        case badHash
    }

    static func modelFolder(_ model: CatalogModel) -> String { "\(model.id)@\(model.hf.revision.prefix(12))" }

    // Paths on the drive, relative to `Almanac Library`.

    static func drivePath(model: CatalogModel, file: CatalogFile) -> String { "models/\(model.id)/\(file.path)" }
    static func drivePath(libraryFile name: String) -> String { "library/\(name)" }
    static func drivePath(mapID: String) -> String { "maps/\(mapID).pmtiles" }
    static func drivePath(mapAsset file: CatalogFile) -> String { "maps/assets/\(file.path)" }

    /// Where `entry` may be installed on this Mac, or why it may not.
    static func target(for entry: DriveManifest.Entry, catalog: Catalog) -> Result<Target, Refusal> {
        guard let parts = DrivePath.components(entry.path) else { return .failure(.unsafePath) }
        guard let manifestHash = KiwixChecksum.validSHA256(entry.sha256) else { return .failure(.badHash) }
        switch entry.kind {
        case .model:
            guard let model = catalog.models.first(where: { $0.id == entry.itemID }) else { return .failure(.unknownItem) }
            guard parts.count >= 3, parts[0] == "models", parts[1] == model.id else { return .failure(.wrongPlace) }
            let rest = parts.dropFirst(2).joined(separator: "/")
            guard let file = model.files.first(where: { $0.path == rest }) else { return .failure(.wrongPlace) }
            guard let pinned = KiwixChecksum.validSHA256(file.sha256), pinned == manifestHash,
                file.bytes.map({ $0 == entry.bytes }) ?? true
            else { return .failure(.notTheCatalogFile) }
            return .success(
                Target(
                    kind: .model, itemID: model.id, destination: ["models", modelFolder(model)] + file.path.split(separator: "/").map(String.init),
                    pinnedSHA256: pinned, pinnedBytes: file.bytes))
        case .library:
            guard let item = catalog.library.first(where: { $0.id == entry.itemID && $0.source == "kiwix" }) else {
                return .failure(.unknownItem)
            }
            guard parts.count == 2, parts[0] == "library", KiwixURLPolicy.isAllowedFileName(parts[1]),
                item.editions.contains(where: { parts[1].hasPrefix($0.filePrefix) })
            else { return .failure(.wrongPlace) }
            return .success(Target(kind: .library, itemID: item.id, destination: ["library", parts[1]]))
        case .map:
            guard let item = catalog.library.first(where: { $0.id == entry.itemID && $0.source == "pmtiles" }) else {
                return .failure(.unknownItem)
            }
            guard parts == ["maps", "\(item.id).pmtiles"] else { return .failure(.wrongPlace) }
            var pinned: String?
            if let sha = item.map?.sha256 {
                guard let valid = KiwixChecksum.validSHA256(sha), valid == manifestHash else { return .failure(.notTheCatalogFile) }
                pinned = valid
            }
            return .success(Target(kind: .map, itemID: item.id, destination: parts, pinnedSHA256: pinned))
        case .mapAsset:
            guard entry.itemID == DriveManifest.mapAssetsID, let assets = catalog.mapAssets else { return .failure(.unknownItem) }
            guard parts.count >= 3, parts[0] == "maps", parts[1] == "assets" else { return .failure(.wrongPlace) }
            let rest = parts.dropFirst(2).joined(separator: "/")
            guard let file = assets.files.first(where: { $0.path == rest }) else { return .failure(.wrongPlace) }
            guard let pinned = KiwixChecksum.validSHA256(file.sha256), pinned == manifestHash,
                file.bytes.map({ $0 == entry.bytes }) ?? true
            else { return .failure(.notTheCatalogFile) }
            return .success(Target(kind: .mapAsset, itemID: entry.itemID, destination: parts, pinnedSHA256: pinned, pinnedBytes: file.bytes))
        }
    }
}

// MARK: - Files on a drive

/// Checks a file on a drive before anything reads it: every folder on the way and the file
/// itself are real (never symbolic links), the file is a regular file, and it resolves inside
/// the folder it's looked up in.
enum DriveFileCheck {
    enum Problem: Error, Equatable {
        case missing
        case symbolicLink
        case notAFile
        case outside
    }

    /// The file at `components` under `root`, and its size.
    static func regularFile(at components: [String], under root: URL) throws -> (url: URL, bytes: Int64) {
        guard !components.isEmpty else { throw Problem.missing }
        try requireFolder(root)
        var url = root
        for (index, part) in components.enumerated() {
            url = url.appendingPathComponent(part, isDirectory: index < components.count - 1)
            let mode = try fileMode(url)
            if mode == S_IFLNK { throw Problem.symbolicLink }
            if index < components.count - 1 {
                guard mode == S_IFDIR else { throw Problem.notAFile }
            } else {
                guard mode == S_IFREG else { throw Problem.notAFile }
            }
        }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved.hasPrefix(resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/") else { throw Problem.outside }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (url, (attributes[.size] as? NSNumber)?.int64Value ?? 0)
    }

    /// `url` is a real folder, not a symbolic link to one.
    static func requireFolder(_ url: URL) throws {
        let mode = try fileMode(url)
        if mode == S_IFLNK { throw Problem.symbolicLink }
        guard mode == S_IFDIR else { throw Problem.notAFile }
    }

    /// The file type bits of `url` itself (`lstat`: a link is a link).
    static func fileMode(_ url: URL) throws -> mode_t {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw Problem.missing }
        return info.st_mode & S_IFMT
    }
}
