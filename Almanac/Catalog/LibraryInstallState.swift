import Foundation

/// How much of a Library item is on this Mac.
enum LibraryInstallState: Equatable, Sendable {
    case notInstalled
    /// Some of the files of an item made of several (a download stopped between them): Get
    /// fetches the rest.
    case partial(missing: [CatalogZimVariant])
    /// Only an earlier, smaller edition (WikiMed's "mini"). It works; Settings offers the current one.
    case earlier(CatalogZimVariant)
    case installed

    /// What the files still to get add up to, for a partly installed item.
    var missingBytes: Int64 {
        guard case .partial(let missing) = self else { return 0 }
        return missing.reduce(0) { $0 + $1.bytes }
    }

    /// Whether Get has something to fetch. An earlier edition is left as it is unless the user
    /// asks for the current one in Settings.
    var needsDownload: Bool {
        switch self {
        case .notInstalled, .partial: return true
        case .earlier, .installed: return false
        }
    }
}

extension CatalogLibraryItem {
    /// How much of it is here, given whether a Library file of a Kiwix name and flavour is
    /// (`existing`, e.g. a file on disk or an open archive). A Wikipedia counts as installed with
    /// any of its editions.
    func installState(existing: (CatalogZimVariant) -> Bool) -> LibraryInstallState {
        if let members {
            let missing = members.filter { !existing($0) }
            if missing.isEmpty { return .installed }
            return missing.count == members.count ? .notInstalled : .partial(missing: missing)
        }
        if variants.contains(where: existing) { return .installed }
        if let old = earlier?.first(where: existing) { return .earlier(old) }
        return .notInstalled
    }

    /// Every file that counts as this item: its editions or files, and earlier editions.
    var editions: [CatalogZimVariant] { variants + (earlier ?? []) }

    /// The download of one of its files: a Wikipedia edition or a file of an item made of
    /// several. DownloadManager keeps it under this id, so pause, resume, retry and a restart
    /// carry on with that file.
    func groupID(for variant: CatalogZimVariant) -> String { "\(id):\(variant.kiwixName)_\(variant.flavour)" }

    /// The file of an item made of several that comes next: the first not on this Mac.
    func nextMember(existing: (CatalogZimVariant) -> Bool) -> CatalogZimVariant? {
        members?.first { !existing($0) }
    }

    /// The title of a section of Settings › Library (`group`).
    static func groupTitle(_ group: String) -> String {
        ["know-how": "Know-how"][group] ?? group.capitalized
    }
}

extension Catalog {
    /// The sections of Settings › Library after the main list, in catalog order.
    var libraryGroups: [String] {
        var groups: [String] = []
        for item in library where item.source == "kiwix" {
            if let group = item.group, !groups.contains(group) { groups.append(group) }
        }
        return groups
    }
}
