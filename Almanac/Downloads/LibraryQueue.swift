import Foundation

/// What onboarding chose to download, one at a time in priority order (the model first, then the
/// Library by rank), so quitting partway leaves the most useful things on this Mac.
///
/// `DownloadManager` runs every download it's given at once, so `AppState` feeds it from here:
/// it starts the head, and when that download finishes or fails (a failure never holds up the
/// rest) it drops it and starts the next. A paused head waits for Resume. The entries not yet
/// finished are kept in `AppPreferences.pendingLibrary`, so after a quit the rest carries on in
/// the same order once the unfinished download is restored. Cancelling a download drops it here
/// too. Pure: `AppState` supplies what's on disk and what's downloading.
struct LibraryQueue: Equatable, Sendable {
    /// A model or Library item by catalog id, with a Wikipedia's edition (a `chooseOne` key, or
    /// "test" for the English sample).
    struct Entry: Codable, Hashable, Sendable {
        var id: String
        var variant: String?
    }

    enum Step: Equatable {
        /// Start this download.
        case start(Entry)
        /// The head is downloading or paused.
        case wait
        /// Nothing left.
        case done
    }

    private(set) var entries: [Entry]
    /// The entry started in this run, not kept across launches.
    private(set) var started: String?

    init(entries: [Entry] = []) {
        var seen: Set<String> = []
        self.entries = entries.filter { seen.insert($0.id).inserted }
    }

    var isEmpty: Bool { entries.isEmpty }

    func contains(_ id: String) -> Bool { entries.contains { $0.id == id } }

    /// Asked for now (the Map page's "Get maps for your area"): these go first, in this order, ahead
    /// of anything not started yet. One already in the queue moves up rather than appearing twice.
    /// A head that's already downloading keeps going beside them.
    mutating func putFirst(_ more: [Entry]) {
        var seen: Set<String> = []
        let first = more.filter { seen.insert($0.id).inserted }
        entries = first + entries.filter { !seen.contains($0.id) }
    }

    /// A download ended, finished or failed, or was cancelled: it leaves the queue.
    mutating func remove(_ id: String) {
        entries.removeAll { $0.id == id }
        if started == id { started = nil }
    }

    /// What to do now. Entries with nothing left to download (`isDone`: on disk, or gone from
    /// the catalog) are dropped; a head that's already downloading or paused (`isUnfinished`,
    /// e.g. restored after a relaunch) is waited for.
    mutating func next(isDone: (Entry) -> Bool, isUnfinished: (Entry) -> Bool) -> Step {
        while let head = entries.first {
            if isDone(head) {
                remove(head.id)
                continue
            }
            if started == head.id || isUnfinished(head) {
                started = head.id
                return .wait
            }
            started = head.id
            return .start(head)
        }
        started = nil
        return .done
    }
}
