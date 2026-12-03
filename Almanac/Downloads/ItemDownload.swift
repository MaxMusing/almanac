import Foundation

/// One thing downloading as people see it: a model, or a Library item with all of its files. An
/// item made of several files (`CatalogLibraryItem.members`) downloads them one at a time, each as
/// its own `DownloadGroup`; here they add up to one progress, one state and one set of controls.
struct ItemDownload: Identifiable, Equatable, Sendable {
    /// The model's or Library item's catalog id; a download the catalog doesn't know keeps its own.
    var id: String
    var title: String
    var state: DownloadGroup.State
    var totalBytes: Int64
    var downloadedBytes: Int64
    /// Its downloads that aren't finished: what Pause, Resume, Retry and Cancel act on.
    var groupIDs: [String]
    /// For an item made of several files: the one it's on (from 1) and how many there are.
    var fileIndex: Int?
    var fileCount: Int?
    var error: String?
    /// Why it is `.waiting`.
    var note: String?
    var verifiedFraction: Double?

    var fraction: Double {
        guard totalBytes > 0, downloadedBytes > 0 else { return 0 }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }

    var isActive: Bool { state == .running || state == .waiting || state == .verifying }
    var isUnfinished: Bool { isActive || state == .paused }

    /// The bar follows the whole item. Only a one-file download shows its check filling up; for
    /// several files that would jump back and forth between each file's check and the total.
    var barFraction: Double { state == .verifying && fileCount == nil ? (verifiedFraction ?? 1) : fraction }

    /// "Paused · 1.2 GB of 4.8 GB · File 3 of 12", "Verifying file 3 of 12…", "Verifying… 40%".
    var statusText: String {
        let text = group.statusText
        guard let fileIndex, let fileCount, fileCount > 1, state != .failed, state != .done else { return text }
        if state == .verifying { return "Verifying file \(fileIndex) of \(fileCount)…" }
        return "\(text) · File \(fileIndex) of \(fileCount)"
    }

    /// As one `DownloadGroup`, for the rows and controls built for one (`DownloadRowControls`): its
    /// id is the download that's going (or paused, or failed), which is the only one an item made
    /// of several has at a time.
    var group: DownloadGroup {
        var g = DownloadGroup(id: groupIDs.first ?? id, label: title, totalBytes: totalBytes)
        g.completedBytes = downloadedBytes
        g.state = state
        g.error = error
        g.note = note
        // Several files: the percentage follows the whole item, as the bar does.
        g.verifiedFraction = fileCount == nil ? verifiedFraction : fraction
        return g
    }
}

extension ItemDownload {
    /// The downloads in `groups` as items, in the order they started. `existing` says whether a
    /// Library file is on this Mac, for the files of an item made of several that have no
    /// download (finished earlier, or still to come).
    static func items(_ groups: [DownloadGroup], catalog: Catalog, existing: (CatalogZimVariant) -> Bool) -> [ItemDownload] {
        var order: [String] = []
        var byOwner: [String: [DownloadGroup]] = [:]
        for g in groups {
            let owner = ownerID(of: g.id, catalog: catalog)
            if byOwner[owner] == nil { order.append(owner) }
            byOwner[owner, default: []].append(g)
        }
        return order.map { owner in
            let mine = byOwner[owner] ?? []
            let item = catalog.library.first { $0.id == owner }
            if let item, let members = item.members, !members.isEmpty {
                return combined(item, members: members, groups: mine, existing: existing)
            }
            return single(owner, groups: mine)
        }
    }

    /// The model or Library item a download belongs to: a model's and a one-file item's download
    /// is its id, a file of a Library item's is "<id>:<file>" (`CatalogLibraryItem.groupID`).
    static func ownerID(of groupID: String, catalog: Catalog) -> String {
        if catalog.models.contains(where: { $0.id == groupID }) || catalog.library.contains(where: { $0.id == groupID }) {
            return groupID
        }
        if let colon = groupID.firstIndex(of: ":") {
            let prefix = String(groupID[..<colon])
            if catalog.library.contains(where: { $0.id == prefix }) { return prefix }
        }
        return groupID
    }

    /// A download (or, rarely, two of one item, e.g. two Wikipedia editions) shown as it is.
    private static func single(_ id: String, groups: [DownloadGroup]) -> ItemDownload {
        let total = groups.reduce(Int64(0)) { $0 + max(0, $1.totalBytes) }
        let done = groups.reduce(Int64(0)) { $0 + downloaded($1) }
        var item = ItemDownload(
            id: id, title: groups.first?.label ?? id, state: Self.state(of: groups), totalBytes: total,
            downloadedBytes: total > 0 ? min(done, total) : done, groupIDs: groups.filter { $0.state != .done }.map(\.id))
        describe(&item, from: groups)
        return item
    }

    /// Every file of an item made of several: the one downloading as it goes, the ones already
    /// here as done, and the rest still to come.
    private static func combined(
        _ item: CatalogLibraryItem, members: [CatalogZimVariant], groups: [DownloadGroup],
        existing: (CatalogZimVariant) -> Bool
    ) -> ItemDownload {
        var total: Int64 = 0
        var done: Int64 = 0
        var finished = 0
        var matched: Set<String> = []
        for member in members {
            let size = max(0, member.bytes)
            if let g = groups.first(where: { $0.id == item.groupID(for: member) }) {
                matched.insert(g.id)
                let fileTotal = g.totalBytes > 0 ? g.totalBytes : size
                total += fileTotal
                done += min(downloaded(g), fileTotal)
                if g.state == .done { finished += 1 }
            } else {
                total += size
                if existing(member) {
                    done += size
                    finished += 1
                }
            }
        }
        // A download of a file that's no longer one of the item's still counts while it's here.
        for g in groups where !matched.contains(g.id) {
            total += max(0, g.totalBytes)
            done += downloaded(g)
        }
        var state = Self.state(of: groups)
        // Between two files (the last one finished, the next not started yet) it's still going.
        if state == .done, finished < members.count { state = .running }
        var shown = ItemDownload(
            id: item.id, title: item.name, state: state, totalBytes: total, downloadedBytes: min(done, total),
            groupIDs: groups.filter { $0.state != .done }.map(\.id), fileIndex: min(finished + 1, members.count),
            fileCount: members.count)
        describe(&shown, from: groups)
        return shown
    }

    /// What a download has: everything once it's done, never more than its total.
    private static func downloaded(_ g: DownloadGroup) -> Int64 {
        if g.state == .done, g.totalBytes > 0 { return g.totalBytes }
        let bytes = max(0, g.downloadedBytes)
        return g.totalBytes > 0 ? min(bytes, g.totalBytes) : bytes
    }

    /// Going beats waiting beats checking beats stopped by an error beats paused; done only
    /// when every download is.
    private static func state(of groups: [DownloadGroup]) -> DownloadGroup.State {
        let states = Set(groups.map(\.state))
        for state: DownloadGroup.State in [.running, .waiting, .verifying, .failed, .paused] where states.contains(state) {
            return state
        }
        return .done
    }

    private static func describe(_ item: inout ItemDownload, from groups: [DownloadGroup]) {
        item.error = groups.first { $0.state == .failed }?.error
        item.note = groups.first { $0.state == .waiting }?.note
        item.verifiedFraction = groups.first { $0.state == .verifying }?.verifiedFraction
        // Pause, Resume and Retry act on the download in that state; it goes first.
        if let lead = groups.first(where: { $0.state == item.state }), let i = item.groupIDs.firstIndex(of: lead.id), i > 0 {
            let id = item.groupIDs.remove(at: i)
            item.groupIDs.insert(id, at: 0)
        }
    }
}
