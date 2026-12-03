import Foundation

/// The edition of a Library file, from its Kiwix name: `wikipedia_en_all_nopic_2026-10.zim` is the
/// October 2026 edition of `wikipedia_en_all` + `nopic`.
enum LibraryEdition {
    /// "2026-10" when `fileName` is `prefix` (`CatalogZimVariant.filePrefix`) followed by
    /// `YYYY-MM.zim`; nil for any other name. A file of another flavour that shares the prefix
    /// (`ifixit_en_all_maxi_2026-01.zim` for `ifixit_en_all_`) is never taken for an edition.
    static func date(ofFile fileName: String, prefix: String) -> String? {
        guard fileName.hasPrefix(prefix) else { return nil }
        let rest = String(fileName.dropFirst(prefix.count))
        guard rest.range(of: #"\A\d{4}-\d{2}\.zim\z"#, options: .regularExpression) != nil else { return nil }
        return String(rest.prefix(7))
    }

    /// Whether `candidate` is a later edition of the same Kiwix name and flavour as `installed`.
    static func isNewer(_ candidate: String, than installed: String, prefix: String) -> Bool {
        guard let new = date(ofFile: candidate, prefix: prefix), let old = date(ofFile: installed, prefix: prefix) else {
            return false
        }
        return new > old
    }
}

/// A catalog Library file on this Mac: the newest edition of one of an item's files (a Wikipedia
/// edition, a file of an item made of several, or an earlier edition such as WikiMed's mini).
struct InstalledLibraryFile: Equatable, Sendable {
    var itemID: String
    var variant: CatalogZimVariant
    var fileName: String
    var bytes: Int64
}

/// A newer edition of an installed Library file, of the same Kiwix name and flavour.
struct LibraryUpdate: Identifiable, Equatable, Sendable {
    var itemID: String
    var variant: CatalogZimVariant
    /// The file on this Mac, which stays in use until the new one is downloaded, checked and open.
    var installedFile: String
    /// The file Kiwix offers now.
    var newFile: String
    /// What the new edition is expected to take: the catalog's size, or the installed file's when bigger.
    var bytes: Int64

    var id: String { groupID }

    /// Its download, beside the item's own (`<id>:update:<kiwixName>_<flavour>`): Settings and the
    /// sidebar show it like any download of the item, and Pause, Resume and Cancel act on it.
    var groupID: String { Self.groupID(itemID: itemID, variant: variant) }

    static func groupID(itemID: String, variant: CatalogZimVariant) -> String {
        "\(itemID):update:\(variant.kiwixName)_\(variant.flavour)"
    }

    static func isUpdateDownload(_ id: String) -> Bool { id.contains(":update:") }
}

/// Decides which newer Library editions to download. Pure: `AppState` supplies the files, what
/// Kiwix offers, free space and whether Almanac is idle.
///
/// Where new editions come from: the catalog names each file by Kiwix name and flavour, not by
/// date, and Kiwix's OPDS catalog says which dated file is newest (the same lookup Get uses).
/// An update keeps the name and flavour: text only stays text only, a mini stays a mini (WikiMed's
/// mini → text only is "Get full version", never automatic), and files that aren't catalog
/// editions (added by hand) are left alone. Only files on this Mac are considered, so an item
/// the user removed is never brought back.
enum LibraryUpdatePlanner {
    /// Kiwix is asked at most this often (at launch, then once a day).
    static let checkInterval: TimeInterval = 24 * 3600

    /// Whether it's time to ask Kiwix again. A last check in the future (the clock moved back) counts as due.
    static func isCheckDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        return lastCheck > now || now.timeIntervalSince(lastCheck) >= checkInterval
    }

    /// The catalog's Library files on this Mac (`files`: file name → size), the newest edition of
    /// each name and flavour once, in catalog order. Earlier editions count; maps don't.
    static func installed(catalog: Catalog, files: [String: Int64]) -> [InstalledLibraryFile] {
        var found: [InstalledLibraryFile] = []
        var seen: Set<String> = []
        for item in catalog.library where item.source == "kiwix" {
            for variant in item.editions where seen.insert(variant.filePrefix).inserted {
                let newest = files.keys.filter { LibraryEdition.date(ofFile: $0, prefix: variant.filePrefix) != nil }.max()
                guard let newest else { continue }
                found.append(InstalledLibraryFile(itemID: item.id, variant: variant, fileName: newest, bytes: files[newest] ?? 0))
            }
        }
        return found
    }

    /// The installed files with a newer edition: `newest` maps a file prefix to the file Kiwix
    /// offers now. An older, equal or differently named file is no update.
    static func available(installed: [InstalledLibraryFile], newest: [String: String]) -> [LibraryUpdate] {
        installed.compactMap { file in
            let prefix = file.variant.filePrefix
            guard let offered = newest[prefix], LibraryEdition.isNewer(offered, than: file.fileName, prefix: prefix) else {
                return nil
            }
            return LibraryUpdate(
                itemID: file.itemID, variant: file.variant, installedFile: file.fileName, newFile: offered,
                bytes: max(file.variant.bytes, file.bytes))
        }
    }

    /// When an update may start by itself.
    struct Idle: Equatable, Sendable {
        var online: Bool
        /// Hotspot, cellular or Low Data Mode.
        var metered: Bool
        /// A model is writing an answer.
        var generating: Bool
        /// Something else is downloading.
        var downloading: Bool
        /// Onboarding isn't finished, or its downloads aren't.
        var onboarding: Bool

        var allows: Bool { online && !metered && !generating && !downloading && !onboarding }
    }

    /// The updates to start by themselves now, smallest first. None when "Update Library
    /// automatically" is off or Almanac isn't idle. Skipped: an item with a download of its own
    /// (going, paused or failed: the user's to finish), an edition the user cancelled, and any
    /// update that would leave less than `keepFree` (the recommended Library's 50 GB floor),
    /// counting the ones before it. The old file stays until the new one is in, so free space
    /// must hold the whole new file.
    static func plan(
        available: [LibraryUpdate], autoUpdate: Bool, idle: Idle, busyItems: Set<String>, declined: Set<String>,
        freeBytes: Int64, keepFree: Int64 = RecommendedLibrary.keepFree
    ) -> [LibraryUpdate] {
        guard autoUpdate, idle.allows else { return [] }
        var budget = freeBytes - keepFree
        var picked: [LibraryUpdate] = []
        let candidates = available.filter { !busyItems.contains($0.itemID) && !declined.contains($0.newFile) }
        for update in candidates.sorted(by: { ($0.bytes, $0.groupID) < ($1.bytes, $1.groupID) }) where update.bytes <= budget {
            budget -= update.bytes
            picked.append(update)
        }
        return picked
    }

    /// Whether Update in Settings can start: the new file fits beside the old one.
    static func fits(_ update: LibraryUpdate, freeBytes: Int64) -> Bool { update.bytes < freeBytes }
}

/// Swapping in a new edition, and putting things right after a crash. Works on plain folders,
/// with opening and closing archives passed in, so it's tested with temp folders.
enum LibraryEditionFiles {
    /// Downloads keep a verified Library file in staging as `<file>.zim.new` until it's moved in.
    static let stagingSuffix = ".new"

    enum Outcome: Equatable, Sendable {
        /// The new edition is open and the old file gone.
        case replaced
        /// The new file wasn't a newer edition, couldn't be moved in or didn't open: the old one is untouched.
        case keptOld
        /// The old file was removed while the new one downloaded: the user's choice stands, the new one goes.
        case oldRemoved
    }

    /// Library files (`.zim`) in `directory`, by name, with their sizes.
    static func files(in directory: URL, fileManager: FileManager = .default) -> [String: Int64] {
        let urls = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var out: [String: Int64] = [:]
        for url in urls where url.pathExtension.lowercased() == "zim" {
            out[url.lastPathComponent] = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return out
    }

    /// Moves a downloaded, verified edition (`staged`, `<file>.zim.new`) into `library` beside
    /// `old` and swaps it in: the new file is opened (`open` registers it with the Library and
    /// throws when it isn't a valid archive), then the old one is closed (`closeOld`) and deleted,
    /// last. Anything that fails before that leaves the old file as it was and deletes the new one.
    /// A crash partway leaves both files, which `recover` sorts out at the next launch.
    static func replace(
        old: URL, staged: URL, prefix: String, library: URL, fileManager fm: FileManager = .default,
        open: (URL) throws -> Void, closeOld: (URL) -> Void
    ) -> Outcome {
        var name = staged.lastPathComponent
        if name.hasSuffix(stagingSuffix) { name.removeLast(stagingSuffix.count) }
        guard LibraryEdition.isNewer(name, than: old.lastPathComponent, prefix: prefix) else {
            try? fm.removeItem(at: staged)
            return .keptOld
        }
        guard fm.fileExists(atPath: old.path) else {
            try? fm.removeItem(at: staged)
            return .oldRemoved
        }
        let new = library.appendingPathComponent(name)
        // Never overwrite a file that's already there; it may be open.
        guard !fm.fileExists(atPath: new.path) else {
            try? fm.removeItem(at: staged)
            return .keptOld
        }
        do {
            try fm.moveItem(at: staged, to: new)
        } catch {
            try? fm.removeItem(at: staged)
            return .keptOld
        }
        do {
            try open(new)
        } catch {
            try? fm.removeItem(at: new)
            return .keptOld
        }
        closeOld(old)
        try? fm.removeItem(at: old)
        return .replaced
    }

    /// At launch, before the Library opens: where an update stopped partway and left two editions
    /// of one name and flavour (`prefixes`), keeps the newest that opens (`opens`) and deletes the
    /// others, so search never sees two. Nothing goes when none of them opens. Returns what it deleted.
    @discardableResult
    static func recover(
        library: URL, prefixes: [String], fileManager fm: FileManager = .default, opens: (URL) -> Bool
    ) -> [URL] {
        let names = Array(files(in: library, fileManager: fm).keys)
        var removed: [URL] = []
        for prefix in Set(prefixes).sorted() {
            let editions = names.filter { LibraryEdition.date(ofFile: $0, prefix: prefix) != nil }.sorted(by: >)
            guard editions.count > 1 else { continue }
            let urls = editions.map { library.appendingPathComponent($0) }
            guard let keep = urls.first(where: opens) else { continue }
            for url in urls where url != keep {
                if (try? fm.removeItem(at: url)) != nil { removed.append(url) }
            }
        }
        return removed
    }

    /// Staged Library files (`<file>.zim.new`, and their `.partial` and `.partial.json`) in
    /// `staging` that no unfinished download lists (`referenced`, staged paths), left by a crash
    /// between a download finishing and its file moving in.
    static func orphanedStaging(in staging: URL, referenced: Set<String>, fileManager fm: FileManager = .default) -> [URL] {
        let keep = Set(referenced.map { URL(fileURLWithPath: $0).lastPathComponent })
        let urls = (try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { url in
            var name = url.lastPathComponent
            for suffix in [".partial.json", ".partial"] where name.hasSuffix(suffix) {
                name.removeLast(suffix.count)
                break
            }
            return name.hasSuffix(".zim" + stagingSuffix) && !keep.contains(name)
        }
    }
}
