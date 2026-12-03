import Foundation

/// A download the user started and that hasn't finished, kept in
/// `Application Support/Almanac/downloads/active.json` so it shows as paused (or carries on)
/// after a quit, a crash or a restart.
struct DownloadRecord: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case model, library }

    /// The download group's ID.
    var id: String
    var kind: Kind
    /// Model or Library item ID in the catalog.
    var catalogID: String
    /// The Wikipedia edition, when there's a choice.
    var kiwixName: String?
    var flavour: String?
    var label: String
    var totalBytes: Int64
    var downloadedBytes: Int64 = 0
    /// Files it writes; their `.partial` files (and staging copies under downloads/) go on Cancel.
    var files: [String] = []
    /// The user paused it, so it waits for Resume on the next launch.
    var userPaused = false
    /// The Library file it resolved to, so a new edition published meanwhile doesn't orphan the partial.
    var sourceURL: URL?
    var sourceBytes: Int64?
    var sourceSHA256: String?
    /// For a newer edition of an installed Library file (`LibraryUpdate`): the file it replaces.
    var replaces: String?

    /// Partial files, sidecars and staging copies that Cancel deletes. Finished files outside
    /// `staging` (a model's completed shards, shared map fonts) are left to the caller.
    func cancelDebris(staging: URL) -> [URL] {
        let stagingPath = staging.standardizedFileURL.path
        return files.flatMap { path -> [URL] in
            let file = URL(fileURLWithPath: path)
            var out = [RangeDownloader.partialURL(for: file), RangeDownloader.sidecarURL(for: file)]
            if file.standardizedFileURL.path.hasPrefix(stagingPath + "/") {
                out += [file, file.appendingPathExtension("journal")]
            }
            return out
        }
    }
}

enum DownloadRecordStore {
    static func load(_ url: URL) -> [DownloadRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([DownloadRecord].self, from: data)) ?? []
    }

    static func save(_ records: [DownloadRecord], to url: URL) {
        if records.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(records).write(to: url, options: .atomic)
    }
}
