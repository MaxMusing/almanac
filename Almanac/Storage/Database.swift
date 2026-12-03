import Foundation
import GRDB

final class Database: Sendable {
    static let shared: Database = {
        do {
            return try Database(path: AppPaths.database.path)
        } catch {
            fatalError("Database failed: \(error)")
        }
    }()

    private let dbQueue: DatabaseQueue

    /// For stores that keep their own tables here (`MyFilesStore`).
    var writer: any DatabaseWriter { dbQueue }

    /// The app uses `shared`; tests open their own file.
    init(path: String) throws {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        dbQueue = try DatabaseQueue(path: path, configuration: config)
        try migrator.migrate(dbQueue)
    }

    private var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "thread") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("is_pinned", .boolean).notNull().defaults(to: false)
                t.column("summary", .text)
            }
            try db.create(table: "message") { t in
                t.column("id", .text).primaryKey()
                t.column("thread_id", .text).notNull().references("thread", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("content", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.column("thinking", .text)
                t.column("thinking_duration", .double)
                t.column("citations_json", .text)
            }
            try db.create(table: "memory_fact") { t in
                t.column("id", .text).primaryKey()
                t.column("text", .text).notNull()
                t.column("created_at", .datetime).notNull()
            }
            try db.create(virtualTable: "thread_fts", using: FTS5()) { t in
                t.column("title")
                t.column("summary")
                t.column("thread_id")
            }
            try db.create(table: "document_folder") { t in
                t.column("id", .text).primaryKey()
                t.column("path", .text).notNull()
                t.column("name", .text).notNull()
                t.column("created_at", .datetime).notNull()
            }
            try db.create(virtualTable: "document_fts", using: FTS5()) { t in
                t.column("folder_id")
                t.column("path")
                t.column("title")
                t.column("body")
            }
        }
        migrator.registerMigration("custom-titles-and-memory-notes") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "has_custom_title", .boolean).notNull().defaults(to: false)
            }
            try db.alter(table: "message") { t in
                t.add(column: "memory_note", .text)
            }
        }
        migrator.registerMigration("message_images") { db in
            try db.alter(table: "message") { t in
                t.add(column: "images_json", .text)
            }
        }
        MyFilesStore.registerMigrations(in: &migrator)
        return migrator
    }

    func ensureDefaultThread() throws -> ChatThread {
        try dbQueue.write { db in
            if let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM thread WHERE is_pinned = 1 ORDER BY created_at ASC LIMIT 1"
            ) {
                return Self.thread(from: row)
            }
            let thread = ChatThread(
                id: UUID().uuidString,
                title: "Chat",
                createdAt: Date(),
                updatedAt: Date(),
                isPinned: true,
                summary: nil
            )
            try db.execute(
                sql: """
                    INSERT INTO thread (id, title, created_at, updated_at, is_pinned, summary)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    thread.id, thread.title, thread.createdAt, thread.updatedAt, thread.isPinned,
                    thread.summary,
                ]
            )
            return thread
        }
    }

    func allThreads() throws -> [ChatThread] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM thread ORDER BY is_pinned DESC, updated_at DESC"
            )
            return rows.map(Self.thread(from:))
        }
    }

    func threadIDsWithMessages() throws -> Set<String> {
        try dbQueue.read { db in
            Set(try String.fetchAll(db, sql: "SELECT DISTINCT thread_id FROM message"))
        }
    }

    func searchThreads(_ query: String) throws -> [ChatThread] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return try allThreads() }
        return try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT t.* FROM thread t
                    LEFT JOIN message m ON m.thread_id = t.id
                    WHERE t.title LIKE ? OR IFNULL(t.summary,'') LIKE ? OR m.content LIKE ?
                    ORDER BY t.updated_at DESC
                    LIMIT 50
                    """,
                arguments: ["%\(q)%", "%\(q)%", "%\(q)%"]
            )
            return rows.map(Self.thread(from:))
        }
    }

    func createThread(title: String = "New chat") throws -> ChatThread {
        let thread = ChatThread(
            id: UUID().uuidString,
            title: title,
            createdAt: Date(),
            updatedAt: Date(),
            isPinned: false,
            summary: nil
        )
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO thread (id, title, created_at, updated_at, is_pinned, summary)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    thread.id, thread.title, thread.createdAt, thread.updatedAt, false, nil as String?,
                ]
            )
        }
        return thread
    }

    /// `custom` marks a title the user chose, which generated titles then leave alone.
    func renameThread(id: String, title: String, custom: Bool = false) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    UPDATE thread SET title = ?, updated_at = ?, has_custom_title = (has_custom_title OR ?)
                    WHERE id = ?
                    """,
                arguments: [title, Date(), custom, id]
            )
        }
    }

    /// Sets a generated title unless the user has renamed the thread. Returns whether it changed.
    @discardableResult
    func setGeneratedTitle(id: String, title: String) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE thread SET title = ? WHERE id = ? AND has_custom_title = 0 AND is_pinned = 0",
                arguments: [title, id]
            )
            return db.changesCount > 0
        }
    }

    func deleteMessages(ids: [String]) throws {
        try dbQueue.write { db in
            for id in ids {
                try db.execute(sql: "DELETE FROM message WHERE id = ?", arguments: [id])
            }
        }
    }

    func setThreadUpdatedAt(id: String, date: Date) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE thread SET updated_at = ? WHERE id = ?", arguments: [date, id])
        }
    }

    func deleteMessage(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM message WHERE id = ?", arguments: [id])
        }
    }

    func deleteThread(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM thread WHERE id = ? AND is_pinned = 0", arguments: [id])
        }
    }

    func messages(threadID: String) throws -> [ChatMessage] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM message WHERE thread_id = ? ORDER BY created_at ASC",
                arguments: [threadID]
            )
            return rows.map(Self.message(from:))
        }
    }

    func upsertMessage(_ message: ChatMessage) throws {
        let citations = try JSONEncoder().encode(message.citations)
        let citationsJSON = String(data: citations, encoding: .utf8)
        let imagesJSON = try message.images.isEmpty ? nil : String(data: JSONEncoder().encode(message.images), encoding: .utf8)
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO message (id, thread_id, role, content, created_at, thinking, thinking_duration, citations_json, memory_note, images_json)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                      content = excluded.content,
                      thinking = excluded.thinking,
                      thinking_duration = excluded.thinking_duration,
                      citations_json = excluded.citations_json,
                      memory_note = excluded.memory_note,
                      images_json = excluded.images_json
                    """,
                arguments: [
                    message.id, message.threadID, message.role.rawValue, message.content,
                    message.createdAt, message.thinking, message.thinkingDuration, citationsJSON,
                    message.memoryNote, imagesJSON,
                ]
            )
            try db.execute(
                sql: "UPDATE thread SET updated_at = ? WHERE id = ?",
                arguments: [Date(), message.threadID]
            )
        }
    }

    func memoryFacts() throws -> [MemoryFact] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM memory_fact ORDER BY created_at ASC")
            return rows.map {
                MemoryFact(id: $0["id"], text: $0["text"], createdAt: $0["created_at"])
            }
        }
    }

    func addMemoryFact(_ text: String) throws -> MemoryFact {
        let fact = MemoryFact(id: UUID().uuidString, text: MemoryTools.clean(text), createdAt: Date())
        try dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO memory_fact (id, text, created_at) VALUES (?, ?, ?)",
                arguments: [fact.id, fact.text, fact.createdAt]
            )
        }
        return fact
    }

    @discardableResult
    func updateMemoryFact(id: String, text: String) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE memory_fact SET text = ? WHERE id = ?", arguments: [MemoryTools.clean(text), id])
            return db.changesCount > 0
        }
    }

    @discardableResult
    func deleteMemoryFact(id: String) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM memory_fact WHERE id = ?", arguments: [id])
            return db.changesCount > 0
        }
    }

    func setMemoryFacts(_ facts: [MemoryFact]) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM memory_fact")
            for fact in facts {
                try db.execute(
                    sql: "INSERT INTO memory_fact (id, text, created_at) VALUES (?, ?, ?)",
                    arguments: [fact.id, fact.text, fact.createdAt]
                )
            }
        }
    }

    func addDocumentFolder(name: String, path: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO document_folder (id, path, name, created_at) VALUES (?, ?, ?, ?)",
                arguments: [UUID().uuidString, path, name, Date()]
            )
        }
    }

    func documentFolders() throws -> [(id: String, name: String, path: String)] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM document_folder ORDER BY created_at")
            return rows.map { (id: $0["id"], name: $0["name"], path: $0["path"]) }
        }
    }

    func removeDocumentFolder(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM document_folder WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM document_fts WHERE folder_id = ?", arguments: [id])
        }
    }

    private static func thread(from row: Row) -> ChatThread {
        ChatThread(
            id: row["id"],
            title: row["title"],
            createdAt: row["created_at"],
            updatedAt: row["updated_at"],
            isPinned: row["is_pinned"],
            summary: row["summary"],
            hasCustomTitle: row["has_custom_title"] ?? false
        )
    }

    private static func message(from row: Row) -> ChatMessage {
        var citations: [Citation] = []
        if let json: String = row["citations_json"], let data = json.data(using: .utf8) {
            citations = (try? JSONDecoder().decode([Citation].self, from: data)) ?? []
        }
        var images: [MessageImage] = []
        if let json: String = row["images_json"], let data = json.data(using: .utf8) {
            images = (try? JSONDecoder().decode([MessageImage].self, from: data)) ?? []
        }
        return ChatMessage(
            id: row["id"],
            threadID: row["thread_id"],
            role: ChatMessage.Role(rawValue: row["role"]) ?? .assistant,
            content: row["content"],
            createdAt: row["created_at"],
            thinking: row["thinking"],
            thinkingDuration: row["thinking_duration"],
            citations: citations,
            isStreaming: false,
            memoryNote: row["memory_note"],
            images: images
        )
    }
}
