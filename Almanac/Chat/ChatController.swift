import AppKit
import Foundation

enum ModelStatus: Equatable {
    /// No model chosen or downloaded yet; `fraction` is download progress when known.
    case downloading(name: String, fraction: Double?)
    case loading(name: String)
    case ready(name: String)
    case failed(name: String, message: String)
    case none

    var isReady: Bool { if case .ready = self { true } else { false } }
}

struct ThreadGroup: Identifiable {
    var id: String { title }
    var title: String
    var threads: [ChatThread]
}

/// The answer being written. Only the streaming row and the scroll follower observe it, so a
/// token re-renders one row instead of the sidebar and the whole conversation.
@MainActor
final class LiveAnswer: ObservableObject {
    @Published var message: ChatMessage?
    @Published var statusLine: String?

    /// Never changes; finished answers observe this so every row keeps one identity.
    static let idle = LiveAnswer()
}

/// Composer text and focus requests, kept apart so typing re-renders only the composer.
@MainActor
final class ComposerModel: ObservableObject {
    @Published var draft = ""
    @Published var focusToken = 0
    /// A Library article sent along with the next message.
    @Published var attachment: Citation?
}

@MainActor
final class ChatController: ObservableObject {
    @Published var threads: [ChatThread] = []
    /// Threads with at least one message; empty ones stay out of the sidebar and search.
    @Published var startedThreadIDs: Set<String> = []
    @Published var selectedThreadID: String?
    @Published var messages: [ChatMessage] = []
    @Published var isGenerating = false
    @Published var generationError: String?
    @Published var readerCitation: Citation?
    @Published var readerVisible = false
    /// The full-page Library is showing in place of the conversation.
    @Published var libraryOpen = false
    @Published var showThreadSearch = false
    @Published var modelStatus: ModelStatus = .none
    /// The message whose Copy button shows a checkmark.
    @Published private(set) var copiedMessageID: String?
    /// The question being edited inline; one at a time.
    @Published var editingMessageID: String?

    let live = LiveAnswer()
    let composer = ComposerModel()

    var draft: String {
        get { composer.draft }
        set { composer.draft = newValue }
    }

    var composerFocusToken: Int {
        get { composer.focusToken }
        set { composer.focusToken = newValue }
    }

    var statusLine: String? {
        get { live.statusLine }
        set { if live.statusLine != newValue { live.statusLine = newValue } }
    }

    let db = Database.shared
    let library = LibraryService.shared
    let downloads = DownloadManager.shared
    let prefs = PreferencesStore.shared

    private var engine: InferenceEngine
    private var generationTask: Task<Void, Never>?
    private var generationToken: UUID?
    private var lastFlush = Date.distantPast
    private var pendingFlush: Task<Void, Never>?
    private var copyReset: Task<Void, Never>?
    /// The most recent answer's tool calls and timings.
    private(set) var lastTrace = AnswerTrace()
    private static let monthFormatter = DateFormatter()

    init(engine: InferenceEngine) {
        self.engine = engine
        reloadThreads()
        if let id = selectedThreadID {
            loadMessages(threadID: id)
        }
    }

    func setEngine(_ engine: InferenceEngine) {
        self.engine = engine
    }

    // MARK: Threads

    var pinnedThread: ChatThread? {
        threads.first { $0.isPinned && startedThreadIDs.contains($0.id) }
    }

    var selectedThread: ChatThread? { threads.first { $0.id == selectedThreadID } }

    func reloadThreads() {
        do {
            _ = try db.ensureDefaultThread()
            threads = try db.allThreads()
            startedThreadIDs = try db.threadIDsWithMessages()
            if selectedThreadID == nil || !threads.contains(where: { $0.id == selectedThreadID }) {
                newChat()
            }
        } catch {
            print("thread load error \(error)")
        }
    }

    /// Unpinned threads grouped by recency, ChatGPT style.
    func threadGroups(now: Date = Date()) -> [ThreadGroup] {
        let cal = Calendar.current
        var order: [String] = []
        var dict: [String: [ChatThread]] = [:]
        let monthFormatter = Self.monthFormatter
        monthFormatter.dateFormat = cal.isDate(now, equalTo: now, toGranularity: .year) ? "MMMM yyyy" : "MMMM"
        for t in threads where !t.isPinned && startedThreadIDs.contains(t.id) {
            let key: String
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: t.updatedAt), to: cal.startOfDay(for: now)).day ?? 0
            if days <= 0 { key = "Today" }
            else if days == 1 { key = "Yesterday" }
            else if days < 7 { key = "Previous 7 days" }
            else if days < 30 { key = "Previous 30 days" }
            else { key = monthFormatter.string(from: t.updatedAt) }
            if dict[key] == nil { order.append(key) }
            dict[key, default: []].append(t)
        }
        return order.map { ThreadGroup(title: $0, threads: dict[$0] ?? []) }
    }

    func loadMessages(threadID: String) {
        messages = (try? db.messages(threadID: threadID)) ?? []
    }

    func selectThread(_ id: String) {
        libraryOpen = false
        guard id != selectedThreadID else { return }
        if isGenerating { stop(restoringDraft: false) }
        generationError = nil
        editingMessageID = nil
        selectedThreadID = id
        loadMessages(threadID: id)
        composerFocusToken += 1
    }

    func newChat() {
        libraryOpen = false
        if isGenerating { stop(restoringDraft: false) }
        generationError = nil
        editingMessageID = nil
        // Reuse an untouched "New chat" instead of piling up empty threads.
        if let empty = threads.first(where: { !$0.isPinned && !startedThreadIDs.contains($0.id) }) {
            selectedThreadID = empty.id
            messages = []
            composerFocusToken += 1
            return
        }
        do {
            let t = try db.createThread()
            threads = (try? db.allThreads()) ?? threads
            selectedThreadID = t.id
            messages = []
            composerFocusToken += 1
        } catch {
            print(error)
        }
    }

    func renameThread(_ id: String, to title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        try? db.renameThread(id: id, title: clean, custom: true)
        threads = (try? db.allThreads()) ?? threads
    }

    func deleteThread(_ id: String) {
        try? db.deleteThread(id: id)
        if selectedThreadID == id { selectedThreadID = nil }
        reloadThreads()
    }

    func searchThreads(_ query: String) -> [ChatThread] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = q.isEmpty ? threads : ((try? db.searchThreads(q)) ?? [])
        return found.filter { startedThreadIDs.contains($0.id) }
    }

    // MARK: Sending

    func send(_ override: String? = nil) {
        let text = (override ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let threadID = selectedThreadID, !isGenerating else { return }
        draft = ""
        generationError = nil
        let attached = composer.attachment.map { [$0] } ?? []
        composer.attachment = nil
        let user = ChatMessage(
            id: UUID().uuidString, threadID: threadID, role: .user, content: text,
            createdAt: Date(), thinking: nil, thinkingDuration: nil, citations: attached,
            isStreaming: false)
        messages.append(user)
        try? db.upsertMessage(user)
        if let t = threads.first(where: { $0.id == threadID }), !t.isPinned, t.title == "New chat" {
            try? db.renameThread(id: threadID, title: Self.title(from: text))
        }
        threads = (try? db.allThreads()) ?? threads
        startedThreadIDs.insert(threadID)
        startGenerating(threadID)
    }

    func regenerate() {
        guard !isGenerating, let threadID = selectedThreadID else { return }
        if let last = messages.last, last.role == .assistant {
            try? db.deleteMessage(id: last.id)
            messages.removeLast()
        }
        guard messages.last?.role == .user else { return }
        generationError = nil
        startGenerating(threadID)
    }

    /// Replaces a question's text, drops everything after it, and answers it again.
    func editMessage(_ id: String, to newText: String) {
        editingMessageID = nil
        let text = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let threadID = selectedThreadID,
            let index = messages.firstIndex(where: { $0.id == id }), messages[index].role == .user
        else { return }
        if isGenerating { stop(restoringDraft: false) }
        generationError = nil
        try? db.deleteMessages(ids: messages[(index + 1)...].map(\.id))
        messages.removeSubrange((index + 1)...)
        messages[index].content = text
        try? db.upsertMessage(messages[index])
        // A new first question gets a new placeholder, and later a new generated title.
        if index == 0, let thread = threads.first(where: { $0.id == threadID }), !thread.isPinned,
            !thread.hasCustomTitle
        {
            try? db.renameThread(id: threadID, title: Self.title(from: text))
        }
        threads = (try? db.allThreads()) ?? threads
        startGenerating(threadID)
    }

    /// Stops the answer. Before any answer text has arrived, the question is withdrawn and goes
    /// back into the composer; after that, the partial answer stays.
    func stop(restoringDraft: Bool = true) {
        guard isGenerating else { return }
        generationTask?.cancel()
        generationTask = nil
        generationToken = nil
        pendingFlush?.cancel()
        pendingFlush = nil
        var answered = false
        if let idx = messages.lastIndex(where: { $0.isStreaming }) {
            if let live = live.message, live.id == messages[idx].id { messages[idx] = live }
            live.message = nil
            messages[idx].isStreaming = false
            if messages[idx].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.remove(at: idx)
            } else {
                answered = true
                try? db.upsertMessage(messages[idx])
            }
        }
        isGenerating = false
        statusLine = nil
        if !answered, restoringDraft, let question = messages.last, question.role == .user {
            withdraw(question)
        }
    }

    private func withdraw(_ question: ChatMessage) {
        try? db.deleteMessage(id: question.id)
        messages.removeLast()
        if messages.isEmpty, let thread = threads.first(where: { $0.id == question.threadID }) {
            startedThreadIDs.remove(thread.id)
            if !thread.isPinned && !thread.hasCustomTitle {
                try? db.renameThread(id: thread.id, title: "New chat")
            }
        }
        threads = (try? db.allThreads()) ?? threads
        draft = question.content
        composerFocusToken += 1
    }

    /// `isGenerating` flips before the task starts, so a stop or thread switch in between
    /// still cancels it.
    private func startGenerating(_ threadID: String) {
        editingMessageID = nil
        isGenerating = true
        generationTask = Task { await generate(for: threadID) }
    }

    static func title(from text: String) -> String {
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
        guard firstLine.count > 48 else { return firstLine }
        let cut = firstLine.prefix(48)
        if let space = cut.lastIndex(of: " ") { return String(cut[..<space]) + "…" }
        return String(cut) + "…"
    }

    private func generate(for threadID: String) async {
        let token = UUID()
        generationToken = token
        isGenerating = true
        statusLine = nil
        lastTrace = AnswerTrace()
        defer {
            if generationToken == token {
                isGenerating = false
                statusLine = nil
                generationToken = nil
            }
        }

        var assistant = ChatMessage(
            id: UUID().uuidString, threadID: threadID, role: .assistant, content: "",
            createdAt: Date(), thinking: nil, thinkingDuration: nil, citations: [],
            isStreaming: true)
        messages.append(assistant)

        var engineMessages = buildMessages(threadID: threadID)
        let libraryTools = library.openItems.isEmpty ? [] : library.toolSpecs()
        let tools = libraryTools + MemoryTools.specs
        var citations: [Citation] = []
        var memoryChanges: [MemoryTools.Change] = []
        var thinkingStart: Date?
        var failure: String?

        if !libraryTools.isEmpty, let question = engineMessages.last(where: { $0.role == .user })?.content {
            let call = EngineToolCall(
                id: "search-\(UUID().uuidString.prefix(8))", name: "search",
                argumentsJSON: Self.json(["queries": [Self.searchQuery(from: question)]]))
            statusLine = Self.statusText(for: call)
            flush(assistant, force: true)
            let at = lastTrace.elapsed
            let (resultText, found) = await executeTool(call, startIndex: 1)
            lastTrace.steps.append(
                .init(name: call.name, arguments: call.argumentsJSON, at: at, result: resultText, forced: true))
            if Task.isCancelled { return }
            citations.append(contentsOf: found)
            engineMessages.append(EngineMessage(role: .assistant, content: "", toolCalls: [call]))
            engineMessages.append(EngineMessage(role: .tool, content: resultText, toolCallID: call.id, name: call.name))
        }

        // Rounds that only touch memory don't use up the library rounds, up to two of them.
        var rounds = 0
        var memoryRounds = 0
        while rounds < 3 {
            var sawTool = false
            var sawLibraryTool = false
            for await event in streamSafe(messages: engineMessages, tools: tools) {
                if Task.isCancelled { return }
                switch event.kind {
                case .thinking(let t):
                    if thinkingStart == nil { thinkingStart = Date() }
                    assistant.thinking = (assistant.thinking ?? "") + t
                    if statusLine == nil { statusLine = "Thinking" }
                    flush(assistant)
                case .text(let t):
                    if let start = thinkingStart {
                        assistant.thinkingDuration = (assistant.thinkingDuration ?? 0) + Date().timeIntervalSince(start)
                        thinkingStart = nil
                    }
                    if assistant.content.isEmpty && t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        continue
                    }
                    if lastTrace.firstTextAt == nil { lastTrace.firstTextAt = lastTrace.elapsed }
                    assistant.content += t
                    statusLine = nil
                    flush(assistant)
                case .toolCalls(let calls):
                    sawTool = true
                    engineMessages.append(
                        EngineMessage(role: .assistant, content: assistant.content, toolCalls: calls))
                    for call in calls {
                        if MemoryTools.handles(call.name) {
                            statusLine = "Updating memory"
                            let (resultText, change) = MemoryTools.run(call, db: db)
                            if let change { memoryChanges.append(change) }
                            assistant.memoryNote = MemoryTools.note(for: memoryChanges)
                            engineMessages.append(
                                EngineMessage(role: .tool, content: resultText, toolCallID: call.id, name: call.name))
                            continue
                        }
                        sawLibraryTool = true
                        statusLine = Self.statusText(for: call)
                        let at = lastTrace.elapsed
                        let (resultText, newCitations) = await executeTool(call, startIndex: citations.count + 1)
                        lastTrace.steps.append(
                            .init(name: call.name, arguments: call.argumentsJSON, at: at, result: resultText))
                        for c in newCitations where !citations.contains(where: { $0.path == c.path && $0.archiveID == c.archiveID }) {
                            citations.append(c)
                        }
                        engineMessages.append(
                            EngineMessage(role: .tool, content: resultText, toolCallID: call.id, name: call.name))
                    }
                    assistant.content = ""
                    assistant.citations = citations
                    flush(assistant, force: true)
                    statusLine = "Writing"
                case .finished:
                    break
                case .error(let e):
                    failure = e
                }
            }
            if !sawTool || failure != nil { break }
            if sawLibraryTool || memoryRounds == 2 {
                rounds += 1
            } else {
                memoryRounds += 1
            }
        }
        if Task.isCancelled { return }

        pendingFlush?.cancel()
        pendingFlush = nil
        live.message = nil
        assistant.isStreaming = false
        lastTrace.rawText = assistant.content
        lastTrace.finishedAt = lastTrace.elapsed
        assistant.content = Self.strippingSourceList(assistant.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        assistant.citations = Self.citationsReferenced(in: assistant.content, from: citations)
        if let failure {
            generationError = failure
        } else if assistant.content.isEmpty {
            generationError = "The model stopped without writing an answer."
        }
        if assistant.content.isEmpty && assistant.citations.isEmpty && assistant.memoryNote == nil {
            messages.removeAll { $0.id == assistant.id }
        } else {
            flush(assistant, force: true)
            try? db.upsertMessage(assistant)
        }
        threads = (try? db.allThreads()) ?? threads
        if failure == nil && !assistant.content.isEmpty {
            generateTitleIfNeeded(threadID: threadID)
        }
    }

    /// After the first answer, asks the model for a short title in the background. It only
    /// replaces the placeholder (the start of the question), never a title the user chose.
    private func generateTitleIfNeeded(threadID: String) {
        guard modelStatus.isReady, messages.count == 2,
            let question = messages.first, question.role == .user,
            let answer = messages.last, answer.role == .assistant,
            let thread = threads.first(where: { $0.id == threadID }),
            !thread.isPinned, !thread.hasCustomTitle,
            thread.title == Self.title(from: question.content) || thread.title == "New chat"
        else { return }
        let request = engine.complete(
            messages: ChatTitle.prompt(question: question.content, answer: answer.content),
            maxTokens: ChatTitle.maxTokens)
        Task { [weak self] in
            guard let raw = try? await request.value, let title = ChatTitle.clean(raw), let self,
                (try? self.db.setGeneratedTitle(id: threadID, title: title)) == true
            else { return }
            self.threads = (try? self.db.allThreads()) ?? self.threads
        }
    }

    /// Keeps chips that the answer cites; if it cites none explicitly, keeps them all.
    private static let stopWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "of", "to", "in", "on", "for", "with", "at", "by", "from", "is", "are",
        "was", "were", "be", "been", "do", "does", "did", "how", "what", "why", "when", "where", "which", "who",
        "whom", "can", "could", "should", "would", "will", "i", "me", "my", "you", "your", "it", "its", "they",
        "them", "their", "this", "that", "these", "those", "there", "about", "tell", "explain", "please", "much",
        "many", "often", "so", "if", "as", "into", "than", "then", "also", "any", "some", "need", "want",
    ]

    /// Keywords for the first Library search, e.g. "solar eclipse causes happen".
    static func searchQuery(from question: String) -> String {
        let words = question.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 1 && !stopWords.contains($0) }
        let query = words.prefix(8).joined(separator: " ")
        return query.isEmpty ? question : query
    }

    private static func json(_ object: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Small models sometimes append their own source list; the chips already show it.
    static func strippingSourceList(_ text: String) -> String {
        let pattern = #"\n+(#{1,4} *|\*\*)(Sources|References|Citations)(\*\*)?:?[ \t]*\n[\s\S]*$"#
        return text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
    }

    static func citationsReferenced(in text: String, from citations: [Citation]) -> [Citation] {
        let cited = citations.filter { text.contains("[\($0.index)]") }
        return cited.isEmpty ? citations : cited
    }

    private static func statusText(for call: EngineToolCall) -> String {
        guard let data = call.argumentsJSON.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return "Searching your Library" }
        if call.name == "read" { return "Reading" }
        if let q = (obj["queries"] as? [String])?.first, !q.isEmpty {
            return "Searching Wikipedia for “\(q)”"
        }
        return "Searching your Library"
    }

    /// Coalesces streamed updates to about 30 per second.
    private func flush(_ message: ChatMessage, force: Bool = false) {
        let now = Date()
        if force || now.timeIntervalSince(lastFlush) > 1.0 / 30 {
            pendingFlush?.cancel()
            pendingFlush = nil
            lastFlush = now
            upsertLocal(message, force: force)
            return
        }
        pendingFlush?.cancel()
        pendingFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(34))
            guard !Task.isCancelled, let self else { return }
            self.lastFlush = Date()
            self.upsertLocal(message, force: false)
        }
    }

    private func streamSafe(messages: [EngineMessage], tools: [EngineToolSpec])
        -> AsyncStream<EngineStreamEvent>
    {
        let engine = self.engine
        return AsyncStream { cont in
            let task = Task {
                do {
                    for try await e in engine.stream(messages: messages, tools: tools) {
                        cont.yield(e)
                    }
                } catch {
                    cont.yield(.init(kind: .error(error.localizedDescription)))
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Streaming updates go to `live`; `messages` changes only when the answer starts, hits a
    /// tool call, or finishes.
    private func upsertLocal(_ message: ChatMessage, force: Bool) {
        if message.isStreaming && !force {
            live.message = message
            return
        }
        if let idx = messages.firstIndex(where: { $0.id == message.id }) {
            messages[idx] = message
        }
        live.message = message.isStreaming ? message : nil
    }

    private func buildMessages(threadID: String) -> [EngineMessage] {
        var out: [EngineMessage] = []
        let facts = (try? db.memoryFacts()) ?? []
        let hasLibrary = !library.openItems.isEmpty
        var system = """
            You are Almanac, a careful, friendly assistant that runs entirely offline on the user's Mac.
            Answer clearly and practically in plain language. Use Markdown: short paragraphs, \
            numbered steps for procedures, and tables only when they help.
            """
        if hasLibrary {
            system += """


                You have an offline Library (Wikipedia and more). Use the search tool for facts, \
                doses, procedures, dates, and anything you are not certain about. Search with 2–3 \
                short keyword queries. Cite sources inline with their numbers, like [1] or [2], \
                right after the sentence they support, and only use numbers that appear in search \
                results. Don't add a list of sources at the end; Almanac shows them. If the Library \
                has nothing relevant, say so and answer carefully from general knowledge.
                """
        }
        system += "\n\n" + MemoryTools.prompt(facts: facts)
        out.append(.init(role: .system, content: system))
        let history = (try? db.messages(threadID: threadID)) ?? messages
        for m in history.suffix(24) where m.role != .system {
            out.append(.init(role: m.role == .user ? .user : .assistant, content: engineContent(for: m)))
        }
        return out
    }

    private func executeTool(_ call: EngineToolCall, startIndex: Int) async -> (String, [Citation]) {
        let reader = library.reader
        return await Task.detached(priority: .userInitiated) {
            Self.runTool(call, startIndex: startIndex, reader: reader)
        }.value
    }

    private nonisolated static func runTool(
        _ call: EngineToolCall, startIndex: Int, reader library: LibraryReader
    ) -> (String, [Citation]) {
        let obj =
            (call.argumentsJSON.data(using: .utf8)).flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            } ?? [:]

        if call.name == "search" {
            var queries = (obj["queries"] as? [String]) ?? []
            if queries.isEmpty, let q = obj["query"] as? String { queries = [q] }
            var seen = Set<String>()
            var unique: [LibrarySearchHit] = []
            for q in queries.prefix(3) {
                for h in library.search(q, limit: 4) where seen.insert(h.id).inserted {
                    unique.append(h)
                }
            }
            unique = Array(unique.prefix(4))
            var citations: [Citation] = []
            var blob: [String] = []
            for (i, h) in unique.enumerated() {
                let plain =
                    library.readPlain(archiveID: h.archiveID, path: h.path, maxChars: 1800) ?? h.snippet ?? ""
                let n = startIndex + i
                citations.append(
                    Citation(
                        id: UUID().uuidString, index: n, title: h.title, path: h.path,
                        archiveID: h.archiveID, snippet: Self.passage(plain)))
                blob.append("[\(n)] \(h.title)\n\(plain)")
            }
            if blob.isEmpty { return ("No Library articles matched these queries.", []) }
            return (blob.joined(separator: "\n\n"), citations)
        }

        if call.name == "read" {
            let path = obj["path"] as? String ?? ""
            let archiveID = (obj["archive_id"] as? String) ?? library.archiveIDs.first ?? ""
            let plain = library.readPlain(archiveID: archiveID, path: path, maxChars: 4000) ?? ""
            let title = library.readHTML(archiveID: archiveID, path: path)?.title ?? path
            let citation = Citation(
                id: UUID().uuidString, index: startIndex, title: title, path: path,
                archiveID: archiveID, snippet: Self.passage(plain))
            return (plain.isEmpty ? "Article not found." : "[\(startIndex)] \(title)\n\(plain)", plain.isEmpty ? [] : [citation])
        }

        return ("Unknown tool.", [])
    }

    /// A sentence-sized passage to highlight in the reader.
    private nonisolated static func passage(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        let start = flat.firstIndex(where: { $0.isLetter }) ?? flat.startIndex
        let body = String(flat[start...])
        var searchFrom = body.startIndex
        while let end = body[searchFrom...].firstIndex(where: { ".!?".contains($0) }) {
            let length = body.distance(from: body.startIndex, to: end)
            if length > 240 { break }
            let next = body.index(after: end)
            if length > 40, next == body.endIndex || body[next] == " " { return String(body[...end]) }
            searchFrom = next
        }
        let clipped = body.prefix(200)
        guard clipped.count == 200, let space = clipped.lastIndex(of: " ") else { return String(clipped) }
        return String(clipped[..<space])
    }

    // MARK: Reader

    /// Whether the reader's content plays its entrance: when a click opens it, not a shortcut.
    private(set) var readerEnters = false
    /// Bumped each time the reader opens from closed, so it starts fresh.
    @Published private(set) var readerSession = 0

    // The reader column snaps open and closed: animating its width would reflow the whole
    // conversation on every frame. ReaderPanel animates its own content instead.
    func openCitation(_ c: Citation) {
        presentReader(entering: NSApp.currentEvent?.type != .keyDown) { readerCitation = c }
    }

    func openLibrary() {
        presentReader(entering: NSApp.currentEvent?.type != .keyDown) { readerCitation = nil }
    }

    func closeReader() {
        DS.Motion.snap { readerVisible = false }
    }

    func toggleReader() {
        if readerVisible {
            closeReader()
        } else {
            presentReader(entering: false) {}
        }
    }

    private func presentReader(entering: Bool, _ update: () -> Void) {
        DS.Motion.snap {
            if !readerVisible {
                readerEnters = entering
                readerSession += 1
            }
            update()
            readerVisible = true
        }
    }

    func askAboutArticle() {
        guard let c = readerCitation else { return }
        attach(ArticleRef(archiveID: c.archiveID, path: c.path, title: c.title))
    }

    /// Copies and shows a checkmark on the message for 1.5 s of time spent in Almanac.
    func copy(_ message: ChatMessage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.content, forType: .string)
        copiedMessageID = message.id
        copyReset?.cancel()
        copyReset = Task { [weak self] in
            do { try await ActiveClock.sleep(1.5) } catch { return }
            self?.copiedMessageID = nil
        }
    }

    func copyLastAnswer() {
        if let last = messages.last(where: { $0.role == .assistant }) { copy(last) }
    }
}
