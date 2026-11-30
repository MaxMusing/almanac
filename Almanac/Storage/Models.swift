import Foundation

struct ChatThread: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var isPinned: Bool
    var summary: String?
    /// The user renamed it; generated titles never replace it.
    var hasCustomTitle = false
}

struct ChatMessage: Identifiable, Hashable, Sendable {
    var id: String
    var threadID: String
    var role: Role
    var content: String
    var createdAt: Date
    var thinking: String?
    var thinkingDuration: TimeInterval?
    var citations: [Citation]
    var isStreaming: Bool
    /// "Saved to memory" or "Updated memory" when this answer changed what Almanac remembers.
    var memoryNote: String? = nil

    enum Role: String, Sendable { case user, assistant, system }
}

struct Citation: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var index: Int
    var title: String
    var path: String
    var archiveID: String
    var snippet: String?
}

struct MemoryFact: Identifiable, Hashable, Sendable {
    var id: String
    var text: String
    var createdAt: Date
}

struct DownloadProgress: Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var fraction: Double
    var bytesDownloaded: Int64
    var bytesTotal: Int64
    var state: State

    enum State: String, Sendable { case queued, running, paused, verifying, done, failed }
}
