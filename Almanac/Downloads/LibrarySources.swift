import Foundation

/// Where each installed Library file came from and the SHA-256 Kiwix published for it, kept after
/// the download has finished (the download's own record goes then). A drive made by Almanac
/// carries these with the files, and a Mac that installs from the drive keeps them the same way,
/// so the Library knows its sources on both Macs.
///
/// Kept in `library/.sources.json`, keyed by file name. Only entries a download could have made
/// are kept: a kiwix.org https link to a file of exactly that name, and a valid SHA-256.
struct LibrarySource: Codable, Equatable, Sendable {
    var url: URL
    var sha256: String
    var bytes: Int64?

    /// Whether this is a source a Library download could have: an allowed kiwix.org file named
    /// `fileName`, with a valid SHA-256.
    func isValid(forFile fileName: String) -> Bool {
        KiwixURLPolicy.isAllowedFile(url) && url.lastPathComponent == fileName && KiwixChecksum.validSHA256(sha256) != nil
            && (bytes ?? 0) >= 0
    }
}

enum LibrarySourceStore {
    static let fileName = ".sources.json"

    static func url(in library: URL) -> URL { library.appendingPathComponent(fileName) }

    /// The sources kept in `library`, valid ones only. An entry may name a file that has since
    /// been removed or is still being swapped in by an update; callers look up the files they have.
    static func load(library: URL) -> [String: LibrarySource] {
        guard let data = try? Data(contentsOf: url(in: library)),
            let all = try? JSONDecoder().decode([String: LibrarySource].self, from: data)
        else { return [:] }
        return all.filter { name, source in source.isValid(forFile: name) }
    }

    /// Remembers where `fileName` came from. Ignores a source that fails `LibrarySource.isValid`.
    static func remember(_ source: LibrarySource, forFile fileName: String, library: URL) {
        guard source.isValid(forFile: fileName) else { return }
        var all = load(library: library)
        all[fileName] = LibrarySource(url: source.url, sha256: source.sha256.lowercased(), bytes: source.bytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(all).write(to: url(in: library), options: .atomic)
    }
}
