import Foundation

/// Writes one answer. The model decides whether to call tools (searching and reading the
/// Library, or any other `AgentTool`); the agent runs each call, feeds the result back, and
/// repeats until the model answers. Library articles it was shown are collected in `ledger`
/// so the answer's citations can be resolved against them.
@MainActor
final class AnswerAgent {
    enum Event {
        case status(String?)
        case thinking(String)
        case text(String)
        /// Text written before a tool call was preamble ("Let me look that up"), not the answer.
        case discardText
        /// A tool did something the app shows, like saving to memory.
        case effect(ToolEffect)
    }

    /// Rounds of research before the model is told to answer with what it has.
    static let maxToolRounds = 2
    /// Rounds that only call bookkeeping tools (memory) and so don't count as research.
    static let maxFreeRounds = 2

    private let engine: InferenceEngine
    private let tools: [any AgentTool]
    /// Added to the newest question as the model sees it. A small model follows a rule next to
    /// the question far more reliably than the same rule in the system prompt.
    private let turnNote: String?
    private(set) var ledger = SourceLedger()
    private(set) var trace = AnswerTrace()
    private(set) var failure: String?

    init(engine: InferenceEngine, tools: [any AgentTool], turnNote: String? = nil) {
        self.engine = engine
        self.tools = tools
        self.turnNote = turnNote
    }

    /// Runs the model until it answers and returns the answer's raw text.
    func run(_ messages: [EngineMessage], onEvent: (Event) -> Void) async -> String {
        var conversation = messages
        if let turnNote, let last = conversation.lastIndex(where: { $0.role == .user }) {
            conversation[last].content += "\n\n" + turnNote
        }
        let specs = tools.map(\.spec)
        let canResearch = tools.contains { $0.countsAsResearch }
        var toolRounds = 0
        var freeRounds = 0
        var retriedRejected = false
        var retriedUnsearched = false
        var retriedWithoutPictures = false

        while true {
            var text = ""
            var calls: [EngineToolCall] = []
            var rejected: [String] = []
            var citedUnsearched = false
            streaming: for await event in stream(conversation, tools: specs) {
                if Task.isCancelled { return text }
                switch event.kind {
                case .thinking(let t):
                    onEvent(.thinking(t))
                case .text(let t):
                    if text.isEmpty && t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    if trace.firstTextAt == nil { trace.firstTextAt = trace.elapsed }
                    text += t
                    onEvent(.text(t))
                    // Citations before any tool ran can only be made up.
                    if toolRounds == 0, !retriedUnsearched, canResearch, t.contains("]"),
                        !CitationResolver.markers(in: text).isEmpty
                    {
                        citedUnsearched = true
                        break streaming
                    }
                case .toolCalls(let c):
                    calls = c
                case .rejectedToolCall(let raw):
                    rejected.append(raw)
                    trace.rejectedCalls.append(raw)
                case .usage(let usage):
                    trace.passes.append(usage)
                case .finished:
                    break
                case .error(let e):
                    failure = e
                }
            }
            if Task.isCancelled { return text }
            // The vision load failed on a read with scanned pages: their text is in the results.
            if failure == ImageHistory.cantReadMessage, !retriedWithoutPictures,
                conversation.contains(where: { $0.role == .tool && !$0.images.isEmpty })
            {
                retriedWithoutPictures = true
                failure = nil
                conversation = conversation.map(ScannedPages.withoutPictures)
                if !text.isEmpty { discard(onEvent) }
                continue
            }
            if failure != nil { return text }

            if citedUnsearched {
                retriedUnsearched = true
                trace.nudges.append("cited before searching: \(text.suffix(120))")
                discard(onEvent)
                conversation.append(
                    EngineMessage(
                        role: .user,
                        content:
                            "(Nothing has been searched yet, so there are no sources to cite. Call search with keyword queries first, then answer from its results.)"
                    ))
                continue
            }

            if calls.isEmpty {
                // A tool call the parser couldn't read and nothing else: ask once for a clean retry.
                let bare = Self.withoutToolMarkup(text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rejected.isEmpty && bare.isEmpty && !retriedRejected {
                    retriedRejected = true
                    conversation.append(EngineMessage(role: .assistant, content: rejected.joined(separator: "\n")))
                    conversation.append(
                        EngineMessage(
                            role: .user,
                            content:
                                "(That tool call couldn't be read. Call the tool again with valid JSON arguments, or answer directly.)"
                        ))
                    if !text.isEmpty { discard(onEvent) }
                    continue
                }
                trace.rawText = text
                trace.finishedAt = trace.elapsed
                return Self.withoutToolMarkup(text)
            }

            let research = calls.contains { call in
                tools.first { $0.spec.name == call.name }?.countsAsResearch ?? true
            }
            if research || freeRounds >= Self.maxFreeRounds {
                toolRounds += 1
            } else {
                freeRounds += 1
            }
            conversation.append(EngineMessage(role: .assistant, content: text, toolCalls: calls))
            if !text.isEmpty { discard(onEvent) }
            for call in calls {
                let result = await execute(call, overLimit: toolRounds > Self.maxToolRounds, onEvent: onEvent)
                if Task.isCancelled { return "" }
                conversation.append(
                    EngineMessage(role: .tool, content: result.text, toolCallID: call.id, name: call.name, images: result.images))
            }
            if toolRounds > Self.maxToolRounds + 1 {
                trace.rawText = text
                trace.finishedAt = trace.elapsed
                return Self.withoutToolMarkup(text)
            }
        }
    }

    /// Throws away the text streamed so far; the answer's first words come later.
    private func discard(_ onEvent: (Event) -> Void) {
        trace.firstTextAt = nil
        onEvent(.discardText)
    }

    private func execute(
        _ call: EngineToolCall, overLimit: Bool, onEvent: (Event) -> Void
    ) async -> (text: String, images: [EngineImage]) {
        let at = trace.elapsed
        let arguments = ToolArguments(json: call.argumentsJSON)
        let result: String
        var images: [EngineImage] = []
        if overLimit {
            result = "That's enough research. Answer now with the results you already have."
        } else if let tool = tools.first(where: { $0.spec.name == call.name }) {
            onEvent(.status(tool.status(for: arguments, ledger: ledger)))
            let outcome = await tool.run(arguments, ledger: ledger)
            ledger = outcome.ledger
            result = outcome.text
            images = outcome.images
            if let effect = outcome.effect { onEvent(.effect(effect)) }
        } else {
            let names = tools.map(\.spec.name).joined(separator: ", ")
            result = "There's no tool called \(call.name). You can use: \(names)."
        }
        trace.steps.append(
            .init(name: call.name, arguments: call.argumentsJSON, at: at, result: result, seconds: trace.elapsed - at))
        return (result, images)
    }

    private func stream(_ messages: [EngineMessage], tools: [EngineToolSpec]) -> AsyncStream<EngineStreamEvent> {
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

    /// Tool-call markup the parser didn't turn into a call shouldn't reach the answer.
    static func withoutToolMarkup(_ text: String) -> String {
        let patterns = [
            #"<tool_call>[\s\S]*?(?:</tool_call>|$)"#,
            #"<\|tool_call>[\s\S]*?(?:<tool_call\|>|$)"#,
            #"<function=[\s\S]*?(?:</function>|$)"#,
            #"</?tool_call>"#,
        ]
        return patterns.reduce(text) {
            $0.replacingOccurrences(of: $1, with: "", options: .regularExpression)
        }
    }
}
