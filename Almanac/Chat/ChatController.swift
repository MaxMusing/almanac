import AppKit
import Foundation

enum ModelStatus: Equatable {
    /// No model chosen or downloaded yet; `fraction` is download progress when known.
    case downloading(name: String, fraction: Double?)
    /// Installed but missing some small files, which are being fetched.
    case repairing(name: String)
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
    /// Photos sent along with the next message, already downscaled and saved.
    @Published var images: [MessageImage] = []
    /// Photos still being prepared.
    @Published var preparing = 0
    /// Files just added to My files from the chat (ids); the next question points the model at them.
    @Published var files: [String] = []
    /// A short, calm line under the attachments ("That image is too small to read.").
    @Published var notice: String?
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
    /// The page beside the sidebar: the conversation, the full-page Library or the Map.
    @Published private(set) var navigation = MainNavigation()
    @Published var showThreadSearch = false
    @Published var modelStatus: ModelStatus = .none {
        didSet { if modelStatus.isReady && !oldValue.isReady { prewarm() } }
    }
    /// The message whose Copy button shows a checkmark.
    @Published private(set) var copiedMessageID: String?
    /// The question being edited inline; one at a time.
    @Published var editingMessageID: String?
    /// The suggestions under an empty chat: picked again for each new chat or thread switch, and
    /// held while it shows, so typing, resizing or a model status change never reshuffles them.
    @Published var starters = StarterPrompts.classic
    /// The photo shown large over the conversation.
    @Published var previewImage: MessageImage?

    let live = LiveAnswer()
    let composer = ComposerModel()

    var destination: MainDestination { navigation.destination }

    /// Shows the Library or the Map (or the conversation) beside the sidebar.
    func show(_ page: MainDestination) {
        navigation.show(page)
    }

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
    /// Threads waiting for a generated title, with the placeholder title it may replace.
    private var pendingTitles: [(threadID: String, prompt: [EngineMessage], placeholder: String)] = []
    private var titleTask: Task<Void, Never>?
    private var lastFlush = Date.distantPast
    private var pendingFlush: Task<Void, Never>?
    private var copyReset: Task<Void, Never>?
    var noticeReset: Task<Void, Never>?
    /// The My files each question was sent with (`ComposerFiles.hint`), by message id, while Almanac runs.
    private var questionFiles: [String: [String]] = [:]
    /// The most recent answer's tool calls and timings.
    private(set) var lastTrace = AnswerTrace()
    private static let monthFormatter = DateFormatter()

    init(engine: InferenceEngine) {
        self.engine = engine
        reloadThreads()
        if let id = selectedThreadID {
            loadMessages(threadID: id)
        }
        NotificationCenter.default.addObserver(forName: .memoryDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // An answer's own memory changes are picked up when it finishes.
                guard let self, !self.isGenerating else { return }
                self.prewarm()
            }
        }
    }

    /// Prefills the system prompt and tools in the background, so the next question starts
    /// from a cached prefix.
    func prewarm() {
        guard modelStatus.isReady else { return }
        engine.prewarm(messages: [systemMessage()], tools: agentTools().map(\.spec))
    }

    func setEngine(_ engine: InferenceEngine) {
        self.engine = engine
    }

    /// How big a photo the model can read, or nil when it can't read photos (or isn't ready).
    var imageInput: ImageInputSpec? {
        modelStatus.isReady ? engine.imageInput : nil
    }

    /// Drops queued titles and waits for background generations (prewarming) to finish.
    func engineIdle() async {
        titleTask?.cancel()
        pendingTitles.removeAll()
        await engine.idle()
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
            if days <= 0 {
                key = "Today"
            } else if days == 1 {
                key = "Yesterday"
            } else if days < 7 {
                key = "Previous 7 days"
            } else if days < 30 {
                key = "Previous 30 days"
            } else {
                key = monthFormatter.string(from: t.updatedAt)
            }
            if dict[key] == nil { order.append(key) }
            dict[key, default: []].append(t)
        }
        return order.map { ThreadGroup(title: $0, threads: dict[$0] ?? []) }
    }

    func loadMessages(threadID: String) {
        messages = (try? db.messages(threadID: threadID)) ?? []
    }

    func selectThread(_ id: String) {
        navigation.showChat()
        guard id != selectedThreadID else { return }
        if isGenerating { stop(restoringDraft: false) }
        generationError = nil
        editingMessageID = nil
        pickStarters()
        selectedThreadID = id
        loadMessages(threadID: id)
        composerFocusToken += 1
    }

    func newChat() {
        navigation.showChat()
        if isGenerating { stop(restoringDraft: false) }
        generationError = nil
        editingMessageID = nil
        pickStarters()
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

    /// The UI tour keeps the same three, so its screenshots don't change between runs.
    private func pickStarters() {
        starters = UITour.isActive ? StarterPrompts.classic : StarterPrompts.pick(count: 3)
    }

    func renameThread(_ id: String, to title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        try? db.renameThread(id: id, title: clean, custom: true)
        threads = (try? db.allThreads()) ?? threads
    }

    func deleteThread(_ id: String) {
        // The pinned chat is never deleted, so its photos stay.
        let pinned = threads.first { $0.id == id }?.isPinned ?? true
        try? db.deleteThread(id: id)
        if !pinned {
            AttachmentStore.removeThread(id)
            composer.images.removeAll { $0.threadID == id }
        }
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
        // A suggestion sends just its text; the photos wait for the next message.
        let pending = override == nil ? composer.images : []
        guard !text.isEmpty || !pending.isEmpty, let threadID = selectedThreadID, !isGenerating else { return }
        if !pending.isEmpty && imageInput == nil {
            showNotice(ImageHistory.cantReadMessage)
            return
        }
        draft = ""
        generationError = nil
        let attached = composer.attachment.map { [$0] } ?? []
        composer.attachment = nil
        if !pending.isEmpty { composer.images = [] }
        let files = override == nil ? composer.files : []
        if !files.isEmpty { composer.files = [] }
        composer.notice = nil
        var user = ChatMessage(
            id: UUID().uuidString, threadID: threadID, role: .user, content: text,
            createdAt: Date(), thinking: nil, thinkingDuration: nil, citations: attached,
            isStreaming: false)
        user.images = pending.compactMap { AttachmentStore.move($0, toThread: threadID) }
        if !files.isEmpty { questionFiles[user.id] = files }
        messages.append(user)
        try? db.upsertMessage(user)
        // A photo with no question keeps "New chat" until the generated title arrives.
        if let t = threads.first(where: { $0.id == threadID }), !t.isPinned, t.title == "New chat", !text.isEmpty {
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
        scheduleTitles()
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
        composer.images = question.images
        composer.files = questionFiles.removeValue(forKey: question.id) ?? composer.files
        composerFocusToken += 1
    }

    /// `isGenerating` flips before the task starts, so a stop or thread switch in between
    /// still cancels it.
    private func startGenerating(_ threadID: String) {
        editingMessageID = nil
        isGenerating = true
        titleTask?.cancel()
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

        let tools = agentTools()
        let agent = AnswerAgent(
            engine: engine, tools: tools,
            turnNote: tools.contains { $0 is LibrarySearchTool } ? AgentPrompt.turnNote : nil)
        var thinkingStart: Date?
        var memoryChanges: [MemoryTools.Change] = []
        let answer = await agent.run(buildMessages(threadID: threadID)) { event in
            switch event {
            case .status(let text):
                statusLine = text
                flush(assistant, force: true)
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
                assistant.content += t
                statusLine = nil
                flush(assistant)
            case .discardText:
                assistant.content = ""
                flush(assistant, force: true)
            case .effect(.memory(let change)):
                memoryChanges.append(change)
                assistant.memoryNote = MemoryTools.note(for: memoryChanges)
                flush(assistant, force: true)
            }
        }
        lastTrace = agent.trace
        if Task.isCancelled { return }

        pendingFlush?.cancel()
        pendingFlush = nil
        live.message = nil
        assistant.isStreaming = false
        let archiveLanguages = Dictionary(
            library.openItems.compactMap { item in LibraryService.language(ofFile: item.path).map { (item.id, $0) } },
            uniquingKeysWith: { a, _ in a })
        let check = SupportCheck(sources: agent.ledger.sources, archiveLanguages: archiveLanguages, answer: answer)
        let resolved = CitationResolver.resolve(answer, ledger: agent.ledger, check: check)
        assistant.content = resolved.text
        assistant.citations = resolved.citations
        lastTrace.droppedCitations = resolved.dropped
        lastTrace.citationChecks = resolved.checks
        if let failure = agent.failure {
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
        if agent.failure == nil && !assistant.content.isEmpty {
            generateTitleIfNeeded(threadID: threadID)
        }
        if !memoryChanges.isEmpty { prewarm() }
        scheduleTitles()
    }

    /// After the first answer, queues a short title for the thread. It only replaces the
    /// placeholder (the start of the question), never a title the user chose.
    private func generateTitleIfNeeded(threadID: String) {
        guard modelStatus.isReady, messages.count == 2,
            let question = messages.first, question.role == .user,
            let answer = messages.last, answer.role == .assistant,
            let thread = threads.first(where: { $0.id == threadID }),
            !thread.isPinned, !thread.hasCustomTitle,
            thread.title == Self.title(from: question.content) || thread.title == "New chat"
        else { return }
        pendingTitles.removeAll { $0.threadID == threadID }
        let asked = ImageHistory.question(question.content, imageCount: question.images.count)
        pendingTitles.append((threadID, ChatTitle.prompt(question: asked, answer: answer.content), thread.title))
    }

    /// Writes queued titles once the model has been free for a moment, so a quick follow-up
    /// question isn't stuck behind one. A question cancels the title in progress; it runs again
    /// after that answer.
    private func scheduleTitles() {
        titleTask?.cancel()
        guard !pendingTitles.isEmpty else { return }
        titleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            while let self, !Task.isCancelled, !self.isGenerating, let next = self.pendingTitles.first {
                let request = self.engine.complete(messages: next.prompt, maxTokens: ChatTitle.maxTokens)
                let raw = await withTaskCancellationHandler {
                    try? await request.value
                } onCancel: {
                    request.cancel()
                }
                if Task.isCancelled { return }
                self.pendingTitles.removeFirst()
                guard let raw, let title = ChatTitle.clean(raw),
                    let thread = self.threads.first(where: { $0.id == next.threadID }),
                    !thread.isPinned, !thread.hasCustomTitle, thread.title == next.placeholder,
                    (try? self.db.setGeneratedTitle(id: next.threadID, title: title)) == true
                else { continue }
                self.threads = (try? self.db.allThreads()) ?? self.threads
            }
        }
    }

    /// Tools the model can call while answering.
    private func agentTools() -> [any AgentTool] {
        var tools: [any AgentTool] = []
        if !library.openItems.isEmpty || MyFiles.shared.hasFiles {
            var names = Dictionary(
                library.openItems.map { ($0.id, library.displayName(archiveID: $0.id)) },
                uniquingKeysWith: { a, _ in a })
            names[MyFilesIndex.archiveID] = MyFilesIndex.name
            tools.append(
                LibrarySearchTool(
                    reader: library.reader, libraryName: libraryName, archiveNames: names, languages: library.languages))
            tools.append(LibraryReadTool(reader: library.reader, pageImages: imageInput))
        }
        if let places = placesTool() { tools.append(places) }
        return tools + MemoryAgentTool.all(db: db)
    }

    /// `places`, while map packs are installed: around the map's centre, or where the map will
    /// open when it hasn't been yet.
    private func placesTool() -> PlacesTool? {
        let maps = MapLibrary.shared
        guard maps.hasPacks, let centre = maps.controller.centre else { return nil }
        return PlacesTool(indexes: maps.places.searchIndexes, centre: centre, indexing: maps.places.indexing)
    }

    /// "Wikipedia" when a Wikipedia archive is open, otherwise "your Library".
    private var libraryName: String {
        library.openItems.contains { library.displayName(archiveID: $0.id) == "Wikipedia" } ? "Wikipedia" : "your Library"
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

    private func systemMessage() -> EngineMessage {
        let facts = (try? db.memoryFacts()) ?? []
        var system = AgentPrompt.base
        if !library.openItems.isEmpty || MyFiles.shared.hasFiles {
            system += "\n\n" + AgentPrompt.library
        }
        if MyFiles.shared.hasFiles {
            system += "\n" + AgentPrompt.myFiles
        }
        if MapLibrary.shared.hasPacks {
            system += "\n\n" + AgentPrompt.places
        }
        system += "\n\n" + MemoryTools.prompt(facts: facts)
        return EngineMessage(role: .system, content: system)
    }

    private func buildMessages(threadID: String) -> [EngineMessage] {
        var out = [systemMessage()]
        let history = (try? db.messages(threadID: threadID)) ?? messages
        for m in history.suffix(24) where m.role != .system {
            if m.role == .assistant {
                out.append(.init(role: .assistant, content: AgentPrompt.historyText(m.content)))
            } else {
                // A photo sent without words is asked about as "What's in this image?".
                var content = ImageHistory.question(engineContent(for: m), imageCount: m.images.count)
                // Files added from the chat with it: search them first.
                let files = (questionFiles[m.id] ?? []).compactMap { MyFiles.shared.file(id: $0) }
                if let hint = ComposerFiles.hint(files) { content += "\n\n" + hint }
                out.append(.init(role: .user, content: content, images: engineImages(for: m)))
            }
        }
        return out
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
