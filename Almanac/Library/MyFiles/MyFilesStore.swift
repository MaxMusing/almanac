import Foundation
import GRDB

/// One of the user's own files, as My files keeps it: Almanac's copy is `<id>.<extension>` in
/// `AppPaths.myFiles`, and the name it had is kept only to show.
struct MyFile: Identifiable, Hashable, Sendable {
    enum Status: String, Sendable { case indexing, ready, failed }

    var id: String
    var title: String
    var originalName: String
    var kind: MyFileKind
    var byteSize: Int64
    var sha256: String
    var pageCount: Int?
    var addedAt: Date
    var status: Status
    var scanned = false
    /// Why reading stopped early or failed, shown quietly on the file's row.
    var note: String?

    var fileName: String { Self.fileName(id: id, kind: kind) }

    static func fileName(id: String, kind: MyFileKind) -> String { "\(id).\(kind.storedExtension)" }

    /// "Apartment lease" for `Apartment lease.pdf`.
    static func title(fromFileName name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Foundation reads ".pdf" as a hidden name with no extension; a name that is only an extension has no title.
        let onlyExtension = trimmed.hasPrefix(".") && !trimmed.dropFirst().contains(".")
        let base = onlyExtension ? "" : (trimmed as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? "Untitled" : base
    }
}

/// Where in a file a citation points: `<fileID>#p<page>` for a PDF's page (from 1),
/// `<fileID>#s<section>` for a passage of anything else (from 0).
struct MyFilePath: Hashable, Sendable {
    enum Anchor: Hashable, Sendable {
        case page(Int)
        case section(Int)
    }

    var fileID: String
    var anchor: Anchor

    init(fileID: String, anchor: Anchor) {
        self.fileID = fileID
        self.anchor = anchor
    }

    init?(_ text: String) {
        let parts = text.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil, let kind = parts[1].first,
            let number = Int(parts[1].dropFirst()), number >= 0
        else { return nil }
        fileID = String(parts[0])
        switch kind {
        case "p" where number >= 1: anchor = .page(number)
        case "s": anchor = .section(number)
        default: return nil
        }
    }

    var text: String {
        switch anchor {
        case .page(let page): "\(fileID)#p\(page)"
        case .section(let section): "\(fileID)#s\(section)"
        }
    }

    var page: Int? {
        if case .page(let page) = anchor { return page }
        return nil
    }
}

/// My files in the app's database: a `my_file` row per file and its text in `my_file_chunk`,
/// an FTS5 table (Porter stemming over unicode61) of passages with their page and position.
struct MyFilesStore: Sendable {
    let writer: any DatabaseWriter

    static func registerMigrations(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("my_files") { db in
            try db.create(table: "my_file") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text).notNull()
                t.column("original_name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("byte_size", .integer).notNull()
                t.column("sha256", .text).notNull().unique()
                t.column("page_count", .integer)
                t.column("added_at", .datetime).notNull()
                t.column("status", .text).notNull()
                t.column("scanned", .boolean).notNull().defaults(to: false)
                t.column("note", .text)
            }
            try db.create(virtualTable: "my_file_chunk", using: FTS5()) { t in
                t.tokenizer = .porter(wrapping: .unicode61())
                t.column("file_id").notIndexed()
                t.column("page").notIndexed()
                t.column("ordinal").notIndexed()
                t.column("scanned").notIndexed()
                t.column("text")
            }
        }
    }

    /// A store on a fresh in-memory database, for tests.
    static func inMemory() throws -> MyFilesStore {
        let queue = try DatabaseQueue()
        var migrator = DatabaseMigrator()
        registerMigrations(in: &migrator)
        try migrator.migrate(queue)
        return MyFilesStore(writer: queue)
    }

    // MARK: Files

    func files() throws -> [MyFile] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM my_file ORDER BY added_at DESC, id").compactMap(Self.file(from:))
        }
    }

    func file(id: String) throws -> MyFile? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM my_file WHERE id = ?", arguments: [id]).flatMap(Self.file(from:))
        }
    }

    func file(sha256: String) throws -> MyFile? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM my_file WHERE sha256 = ?", arguments: [sha256]).flatMap(Self.file(from:))
        }
    }

    func insert(_ file: MyFile) throws {
        try writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO my_file (id, title, original_name, kind, byte_size, sha256, page_count, added_at, status, scanned, note)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    file.id, file.title, file.originalName, file.kind.rawValue, file.byteSize, file.sha256, file.pageCount,
                    file.addedAt, file.status.rawValue, file.scanned, file.note,
                ])
        }
    }

    /// Marks a file to be read again (after a relaunch cut reading short): its passages go.
    func restartIndexing(id: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM my_file_chunk WHERE file_id = ?", arguments: [id])
            try db.execute(sql: "UPDATE my_file SET status = ?, note = NULL WHERE id = ?", arguments: [MyFile.Status.indexing.rawValue, id])
        }
    }

    /// Stores what reading a file gave, in one transaction. Nothing happens for a file removed
    /// meanwhile. Returns whether the file is still there.
    @discardableResult
    func finishIndexing(id: String, chunks: [MyFileChunk], pageCount: Int?, scanned: Bool, note: String?) throws -> Bool {
        try writer.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM my_file WHERE id = ?", arguments: [id]) == true else { return false }
            try db.execute(sql: "DELETE FROM my_file_chunk WHERE file_id = ?", arguments: [id])
            let insert = try db.makeStatement(
                sql: "INSERT INTO my_file_chunk (file_id, page, ordinal, scanned, text) VALUES (?, ?, ?, ?, ?)")
            for chunk in chunks {
                try insert.execute(arguments: [id, chunk.page, chunk.ordinal, chunk.scanned ? 1 : 0, chunk.text])
            }
            try db.execute(
                sql: "UPDATE my_file SET status = ?, page_count = ?, scanned = ?, note = ? WHERE id = ?",
                arguments: [MyFile.Status.ready.rawValue, pageCount, scanned, note, id])
            return true
        }
    }

    func markFailed(id: String, note: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM my_file_chunk WHERE file_id = ?", arguments: [id])
            try db.execute(
                sql: "UPDATE my_file SET status = ?, note = ? WHERE id = ?", arguments: [MyFile.Status.failed.rawValue, note, id])
        }
    }

    /// Removes a file's row and every passage of it.
    func delete(id: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM my_file_chunk WHERE file_id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM my_file WHERE id = ?", arguments: [id])
        }
    }

    // MARK: Passages

    /// A passage full-text search found, with its file's title.
    struct Match: Equatable, Sendable {
        var fileID: String
        var title: String
        var page: Int?
        var ordinal: Int
        var text: String
        var snippet: String
    }

    /// Passages matching an FTS5 query, best first by BM25, ties in file and position order.
    func matches(_ ftsQuery: String, limit: Int) throws -> [Match] {
        try writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT my_file_chunk.file_id AS file_id, my_file_chunk.page AS page, my_file_chunk.ordinal AS ordinal,
                      my_file_chunk.text AS text, my_file.title AS title,
                      snippet(my_file_chunk, 4, '<b>', '</b>', '…', 16) AS snippet, bm25(my_file_chunk) AS score
                    FROM my_file_chunk JOIN my_file ON my_file.id = my_file_chunk.file_id
                    WHERE my_file_chunk MATCH ?
                    ORDER BY score, my_file_chunk.file_id, my_file_chunk.ordinal
                    LIMIT ?
                    """,
                arguments: [ftsQuery, limit])
            return rows.map {
                Match(
                    fileID: $0["file_id"], title: $0["title"], page: $0["page"], ordinal: $0["ordinal"], text: $0["text"],
                    snippet: ($0["snippet"] as String?) ?? "")
            }
        }
    }

    /// A file's passages from `ordinals`, in order.
    func chunks(fileID: String, ordinals: ClosedRange<Int>) throws -> [MyFileChunk] {
        try fetchChunks(
            "WHERE file_id = ? AND ordinal BETWEEN ? AND ?", arguments: [fileID, ordinals.lowerBound, ordinals.upperBound])
    }

    /// The passages of one page of a PDF, in order.
    func chunks(fileID: String, page: Int) throws -> [MyFileChunk] {
        try fetchChunks("WHERE file_id = ? AND page = ?", arguments: [fileID, page])
    }

    /// How many passages a file has.
    func chunkCount(fileID: String) throws -> Int {
        try writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM my_file_chunk WHERE file_id = ?", arguments: [fileID]) ?? 0
        }
    }

    /// Whether a page of a PDF was read from a picture of it.
    func isScanned(fileID: String, page: Int) throws -> Bool {
        try writer.read { db in
            try Bool.fetchOne(
                db, sql: "SELECT 1 FROM my_file_chunk WHERE file_id = ? AND page = ? AND scanned = 1 LIMIT 1",
                arguments: [fileID, page]) == true
        }
    }

    private func fetchChunks(_ condition: String, arguments: StatementArguments) throws -> [MyFileChunk] {
        try writer.read { db in
            try Row.fetchAll(
                db, sql: "SELECT page, ordinal, scanned, text FROM my_file_chunk \(condition) ORDER BY ordinal", arguments: arguments
            )
            .map { MyFileChunk(page: $0["page"], ordinal: $0["ordinal"], text: $0["text"], scanned: ($0["scanned"] as Int?) == 1) }
        }
    }

    private static func file(from row: Row) -> MyFile? {
        guard let kind = MyFileKind(rawValue: row["kind"]) else { return nil }
        return MyFile(
            id: row["id"], title: row["title"], originalName: row["original_name"], kind: kind, byteSize: row["byte_size"],
            sha256: row["sha256"], pageCount: row["page_count"], addedAt: row["added_at"],
            status: MyFile.Status(rawValue: row["status"]) ?? .indexing, scanned: row["scanned"], note: row["note"])
    }
}
