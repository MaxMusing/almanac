import Foundation

/// An article the model was shown during one answer, with the short id it cites it by.
struct Source: Hashable, Sendable {
    var id: Int
    var archiveID: String
    var path: String
    var title: String
    /// Every passage of the article the model was shown, in order.
    var passages: [String]

    var text: String { passages.joined(separator: "\n") }
}

/// Gives every article a tool shows the model a stable short id ([1], [2], …) for the
/// whole answer, and keeps the exact text it was shown so citations can be checked
/// against it.
struct SourceLedger: Sendable {
    private(set) var sources: [Source] = []
    /// Keyword queries the model has searched for, newest last.
    private(set) var queries: [String] = []

    /// The id for this article, assigning the next one if it's new, and records `passage`.
    @discardableResult
    mutating func add(archiveID: String, path: String, title: String, passage: String) -> Int {
        if let i = sources.firstIndex(where: { $0.archiveID == archiveID && $0.path == path }) {
            if !passage.isEmpty && !sources[i].passages.contains(passage) { sources[i].passages.append(passage) }
            return sources[i].id
        }
        let id = sources.count + 1
        sources.append(Source(id: id, archiveID: archiveID, path: path, title: title, passages: [passage]))
        return id
    }

    mutating func noteQuery(_ query: String) {
        queries.append(query)
    }

    func source(id: Int) -> Source? {
        sources.indices.contains(id - 1) ? sources[id - 1] : nil
    }

    func source(title: String) -> Source? {
        let wanted = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sources.first { $0.title.lowercased() == wanted }
    }
}
