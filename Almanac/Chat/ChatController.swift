import Foundation

@MainActor
final class ChatController: ObservableObject {
    @Published var threads: [ChatThread] = []
    @Published var selectedThreadID: String?
    @Published var messages: [ChatMessage] = []
    @Published var draft: String = ""
    @Published var isGenerating = false
    @Published var statusLine: String?
    @Published var readerCitation: Citation?
    @Published var readerVisible = false
    @Published var searchQuery: String = ""
    @Published var showThreadSearch = false

    let db = Database.shared
    let library = LibraryService.shared
    let downloads = DownloadManager.shared
    let prefs = PreferencesStore.shared

    private var engine: InferenceEngine
    private var generationTask: Task<Void, Never>?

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

    func reloadThreads() {
        do {
            let pinned = try db.ensureDefaultThread()
            threads = try db.allThreads()
            if selectedThreadID == nil {
                selectedThreadID = pinned.id
            }
        } catch {
            print("thread load error \(error)")
        }
    }

    func loadMessages(threadID: String) {
        messages = (try? db.messages(threadID: threadID)) ?? []
    }

    func selectThread(_ id: String) {
        selectedThreadID = id
        loadMessages(threadID: id)
    }

    func newChat() {
        do {
            let t = try db.createThread()
            reloadThreads()
            selectThread(t.id)
        } catch {
            print(error)
        }
    }

    func filteredThreads() -> [ChatThread] {
        if searchQuery.isEmpty { return threads }
        return (try? db.searchThreads(searchQuery)) ?? threads
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let threadID = selectedThreadID, !isGenerating else { return }
        draft = ""
        let user = ChatMessage(
            id: UUID().uuidString, threadID: threadID, role: .user, content: text,
            createdAt: Date(), thinking: nil, thinkingDuration: nil, citations: [],
            isStreaming: false)
        messages.append(user)
        try? db.upsertMessage(user)
        // Auto-title
        if let t = threads.first(where: { $0.id == threadID }), t.title == "New chat" || t.title == "Chat" && !t.isPinned {
            try? db.renameThread(id: threadID, title: String(text.prefix(42)))
            reloadThreads()
        } else if let t = threads.first(where: { $0.id == threadID }), t.title == "New chat" {
            try? db.renameThread(id: threadID, title: String(text.prefix(42)))
            reloadThreads()
        }
        generationTask = Task { await generate(for: threadID) }
    }

    func stop() {
        generationTask?.cancel()
        isGenerating = false
        statusLine = nil
    }

    private func generate(for threadID: String) async {
        isGenerating = true
        defer {
            isGenerating = false
            statusLine = nil
        }

        let assistantID = UUID().uuidString
        var assistant = ChatMessage(
            id: assistantID, threadID: threadID, role: .assistant, content: "",
            createdAt: Date(), thinking: nil, thinkingDuration: nil, citations: [],
            isStreaming: true)
        messages.append(assistant)

        var engineMessages = await buildMessages(threadID: threadID)
        let tools = library.openItems.isEmpty ? [] : library.toolSpecs()
        var citations: [Citation] = []
        var thinkingStart: Date?
        var rounds = 0

        while rounds < 3 {
            rounds += 1
            var sawTool = false
            for await event in streamSafe(messages: engineMessages, tools: tools) {
                if Task.isCancelled { return }
                switch event.kind {
                case .thinking(let t):
                    if thinkingStart == nil { thinkingStart = Date() }
                    assistant.thinking = (assistant.thinking ?? "") + t
                    statusLine = "Thinking…"
                    upsertLocal(assistant)
                case .text(let t):
                    if let start = thinkingStart {
                        assistant.thinkingDuration = Date().timeIntervalSince(start)
                        thinkingStart = nil
                    }
                    assistant.content += t
                    statusLine = nil
                    upsertLocal(assistant)
                case .toolCalls(let calls):
                    sawTool = true
                    statusLine = "Searching Wikipedia…"
                    var toolResults: [EngineMessage] = []
                    for call in calls {
                        let (resultText, newCitations) = await executeTool(call)
                        citations.append(contentsOf: newCitations)
                        toolResults.append(
                            EngineMessage(
                                role: .tool, content: resultText, toolCallID: call.id,
                                name: call.name))
                    }
                    assistant.citations = renumber(citations)
                    upsertLocal(assistant)
                    engineMessages.append(
                        contentsOf: toolResults)
                    statusLine = nil
                case .finished:
                    break
                case .error(let e):
                    assistant.content += "\n\n(\(e))"
                    upsertLocal(assistant)
                }
            }
            if !sawTool { break }
        }

        assistant.isStreaming = false
        if assistant.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !citations.isEmpty
        {
            assistant.content =
                "I found relevant Library articles — open a citation chip to read them."
        }
        assistant.citations = renumber(citations)
        upsertLocal(assistant)
        try? db.upsertMessage(assistant)
        // Persist title touch
        reloadThreads()
    }

    private func streamSafe(messages: [EngineMessage], tools: [EngineToolSpec])
        -> AsyncStream<EngineStreamEvent>
    {
        AsyncStream { cont in
            Task {
                do {
                    for try await e in engine.stream(messages: messages, tools: tools) {
                        cont.yield(e)
                    }
                } catch {
                    cont.yield(.init(kind: .error(String(describing: error))))
                }
                cont.finish()
            }
        }
    }

    private func upsertLocal(_ message: ChatMessage) {
        if let idx = messages.firstIndex(where: { $0.id == message.id }) {
            messages[idx] = message
        }
    }

    private func buildMessages(threadID: String) async -> [EngineMessage] {
        var out: [EngineMessage] = []
        let facts = (try? db.memoryFacts()) ?? []
        var system =
            "You are Almanac, a careful offline assistant on the user's Mac. Be clear and practical. Use plain language."
        if !facts.isEmpty {
            system +=
                "\n\nFacts about the user:\n"
                + facts.map { "- \($0.text)" }.joined(separator: "\n")
        }
        out.append(.init(role: .system, content: system))
        let history = (try? db.messages(threadID: threadID)) ?? messages
        for m in history where m.role != .system {
            out.append(
                .init(
                    role: m.role == .user ? .user : .assistant,
                    content: m.content
                ))
        }
        return out
    }

    private func executeTool(_ call: EngineToolCall) async -> (String, [Citation]) {
        guard let data = call.argumentsJSON.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return ("{}", []) }

        if call.name == "search" {
            let queries = (obj["queries"] as? [String]) ?? []
            var allHits: [LibrarySearchHit] = []
            for q in queries.prefix(3) {
                allHits.append(contentsOf: library.searchAttributed(q, limit: 4))
            }
            // unique by path
            var seen = Set<String>()
            var unique: [LibrarySearchHit] = []
            for h in allHits {
                if seen.insert(h.id).inserted { unique.append(h) }
            }
            unique = Array(unique.prefix(4))
            var citations: [Citation] = []
            var blob: [String] = []
            for (i, h) in unique.enumerated() {
                let plain = library.readPlain(archiveID: h.archiveID, path: h.path, maxChars: 1800) ?? h.snippet ?? ""
                citations.append(
                    Citation(
                        id: UUID().uuidString, index: i + 1, title: h.title, path: h.path,
                        archiveID: h.archiveID, snippet: String(plain.prefix(280))))
                blob.append("[\(i+1)] \(h.title)\n\(plain)")
            }
            return (blob.joined(separator: "\n\n"), citations)
        }

        if call.name == "read" {
            let path = obj["path"] as? String ?? ""
            let archiveID =
                (obj["archive_id"] as? String) ?? library.openItems.first?.id ?? ""
            let plain = library.readPlain(archiveID: archiveID, path: path, maxChars: 4000) ?? ""
            let citation = Citation(
                id: UUID().uuidString, index: 1, title: path, path: path, archiveID: archiveID,
                snippet: String(plain.prefix(280)))
            return (plain, plain.isEmpty ? [] : [citation])
        }

        return ("unknown tool", [])
    }

    private func renumber(_ citations: [Citation]) -> [Citation] {
        citations.enumerated().map { i, c in
            var c = c
            c.index = i + 1
            return c
        }
    }

    func openCitation(_ c: Citation) {
        readerCitation = c
        readerVisible = true
    }

    func askAboutArticle() {
        guard let c = readerCitation else { return }
        draft = "Regarding \"\(c.title)\": "
    }
}
