import Foundation

/// Pages read so far while a file is being read, for its row: "Reading… 12 of 80 pages".
struct MyFileProgress: Equatable, Sendable {
    var done: Int
    var total: Int
}

/// The user's own files in the Library ("My files"): adding them, reading them in the
/// background so answers can search and cite them, and removing them. Files stay on this Mac:
/// Almanac reads its own copy, in `AppPaths.myFiles`, and nothing else.
@MainActor
final class MyFiles: ObservableObject {
    static let shared = MyFiles(
        store: MyFilesStore(writer: Database.shared.writer), directory: AppPaths.myFiles, pages: AppPaths.myFilesPages,
        recognizer: MyFilePDF.recognizeText)

    enum AddOutcome: Equatable, Sendable {
        case added(String)
        /// The same file was already here; this is its id.
        case duplicate(String)
        case refused(name: String, MyFileRefusal)
    }

    @Published private(set) var files: [MyFile] = []
    @Published private(set) var progress: [String: MyFileProgress] = [:]
    /// One calm line for each file the last add turned away.
    @Published private(set) var notices: [String] = []
    /// The file to show selected: the one just added, or the one already here when the same
    /// file is added again.
    @Published var highlighted: String?

    let store: MyFilesStore
    let directory: URL
    /// Pictures of pages (see `MyFiles.pageImage`).
    let pages: URL
    /// Reads pages that are only pictures (scans).
    let recognizer: MyFileExtractor.Recognizer?
    private var queue: [String] = []
    private var worker: Task<Void, Never>?
    private var running: (id: String, task: Task<Void, Never>)?

    init(store: MyFilesStore, directory: URL, pages: URL, recognizer: MyFileExtractor.Recognizer?) {
        self.store = store
        self.directory = directory
        self.pages = pages
        self.recognizer = recognizer
        files = (try? store.files()) ?? []
    }

    var hasFiles: Bool { !files.isEmpty }

    func file(id: String) -> MyFile? { files.first { $0.id == id } }

    /// Almanac's copy of a file.
    func url(for file: MyFile) -> URL { directory.appendingPathComponent(file.fileName) }

    /// Adds files to My files, as the Library's Add files… and drops do. Each is copied, then
    /// read in the background. For the chat composer to call too.
    @discardableResult
    static func add(urls: [URL]) async -> [AddOutcome] {
        await shared.importFiles(urls)
    }

    @discardableResult
    func importFiles(_ urls: [URL]) async -> [AddOutcome] {
        notices = []
        let importer = MyFileImporter(directory: directory)
        var outcomes: [AddOutcome] = []
        for url in urls {
            let name = url.lastPathComponent
            let copied = await Task.detached(priority: .userInitiated) { Result { try importer.copy(url) } }.value
            switch copied {
            case .success(let copy):
                outcomes.append(record(copy, name: name))
            case .failure(let error):
                let refusal = error as? MyFileRefusal ?? .unreadable
                outcomes.append(.refused(name: name, refusal))
                notices.append(refusal.message(name: name))
            }
        }
        return outcomes
    }

    private func record(_ copy: MyFileImporter.Copied, name: String) -> AddOutcome {
        if let existing = try? store.file(sha256: copy.sha256) {
            try? FileManager.default.removeItem(at: copy.url)
            highlighted = existing.id
            return .duplicate(existing.id)
        }
        let file = MyFile(
            id: copy.id, title: MyFile.title(fromFileName: name), originalName: name, kind: copy.kind, byteSize: copy.bytes,
            sha256: copy.sha256, pageCount: nil, addedAt: Date(), status: .indexing)
        do {
            try store.insert(file)
        } catch {
            try? FileManager.default.removeItem(at: copy.url)
            notices.append(MyFileRefusal.unreadable.message(name: name))
            return .refused(name: name, .unreadable)
        }
        files.insert(file, at: 0)
        highlighted = file.id
        enqueue(file.id)
        return .added(file.id)
    }

    /// Deletes Almanac's copy of a file, its pictures of pages and everything read from it.
    func remove(id: String) {
        queue.removeAll { $0 == id }
        if running?.id == id { running?.task.cancel() }
        try? store.delete(id: id)
        if let file = file(id: id) { try? FileManager.default.removeItem(at: url(for: file)) }
        MyFilePages.removeCached(fileID: id, in: pages)
        files.removeAll { $0.id == id }
        progress[id] = nil
        if highlighted == id { highlighted = nil }
    }

    func clearNotices() { notices = [] }

    /// At launch: reads again the files a quit cut short, and deletes copies no file owns
    /// (from a crash between copying and recording a file).
    func resumeIndexing() {
        let known = Set(files.map(\.fileName))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where !known.contains(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        for file in files where file.status == .indexing {
            try? store.restartIndexing(id: file.id)
            enqueue(file.id)
        }
    }

    // MARK: Reading

    private func enqueue(_ id: String) {
        guard !queue.contains(id), running?.id != id else { return }
        queue.append(id)
        if worker == nil { worker = Task { await drain() } }
    }

    private func drain() async {
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard let file = file(id: id) else { continue }
            let (store, recognizer, copy) = (self.store, self.recognizer, url(for: file))
            let report: MyFileExtractor.Progress = { [weak self] done, total in
                Task { @MainActor in self?.report(id, done: done, total: total) }
            }
            let task = Task.detached(priority: .utility) {
                MyFileIndexer.index(file, at: copy, store: store, recognizer: recognizer, progress: report)
            }
            running = (id, task)
            await task.value
            running = nil
            progress[id] = nil
            if let updated = try? store.file(id: id), let i = files.firstIndex(where: { $0.id == id }) { files[i] = updated }
        }
        worker = nil
    }

    private func report(_ id: String, done: Int, total: Int) {
        guard running?.id == id else { return }
        progress[id] = MyFileProgress(done: done, total: total)
    }
}

/// Reads one file into the store. Off the main thread.
enum MyFileIndexer {
    static func index(
        _ file: MyFile, at url: URL, store: MyFilesStore, recognizer: MyFileExtractor.Recognizer?,
        progress: MyFileExtractor.Progress? = nil
    ) {
        do {
            let extraction = try MyFileExtractor.extract(url, kind: file.kind, recognizer: recognizer, progress: progress)
            try Task.checkCancellation()
            let chunks = MyFileChunker.chunks(extraction.sections)
            guard !chunks.isEmpty else {
                try store.markFailed(id: file.id, note: MyFileRefusal.noText.rowNote)
                return
            }
            try store.finishIndexing(
                id: file.id, chunks: chunks, pageCount: extraction.pageCount, scanned: extraction.scanned, note: extraction.note)
        } catch is CancellationError {
            // Removed while being read: nothing to record.
        } catch {
            try? store.markFailed(id: file.id, note: (error as? MyFileRefusal ?? .unreadable).rowNote)
        }
    }
}

extension MyFile {
    /// The quiet line under a file's name: "PDF · 80 pages · 2.1 MB", "Reading… 12 of 80 pages".
    func detail(progress: MyFileProgress?) -> String {
        switch status {
        case .indexing:
            guard let progress, progress.total > 1 else { return "Reading…" }
            return "Reading… \(progress.done) of \(progress.total) pages"
        case .failed:
            return note ?? MyFileRefusal.unreadable.rowNote
        case .ready:
            var parts = [scanned ? "Scanned PDF" : kind.displayName]
            if let pageCount { parts.append(pageCount == 1 ? "1 page" : "\(pageCount.formatted()) pages") }
            parts.append(Format.bytes(byteSize))
            if let note { parts.append(note) }
            return parts.joined(separator: " · ")
        }
    }
}
