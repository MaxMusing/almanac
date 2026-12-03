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
    /// Photos attached to a question.
    var images: [MessageImage] = []

    enum Role: String, Sendable { case user, assistant, system }
}

/// A photo attached to a message: a downscaled JPEG in the thread's folder of `AppPaths.attachments`.
struct MessageImage: Identifiable, Hashable, Codable, Sendable {
    var id: String
    /// Inside `AppPaths.attachments`: "<thread id>/<id>.jpg". Only ever read back through
    /// `AttachmentStore.url(for:)`, which keeps it inside that folder.
    var path: String
    var width: Int
    var height: Int

    /// The thread whose folder holds it.
    var threadID: String { String(path.split(separator: "/").first ?? "") }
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
