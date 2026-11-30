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
    }

    /// Rounds of tool calls before the model is told to answer with what it has.
    static let maxToolRounds = 4

    private let engine: InferenceEngine
    private let tools: [any AgentTool]
    private(set) var ledger = SourceLedger()
    private(set) var trace = AnswerTrace()
    private(set) var failure: String?

    init(engine: InferenceEngine, tools: [any AgentTool]) {
        self.engine = engine
        self.tools = tools
    }

    /// Runs the model until it answers and returns the answer's raw text.
    func run(_ messages: [EngineMessage], onEvent: (Event) -> Void) async -> String {
        var conversation = messages
        let specs = tools.map(\.spec)
        var toolRounds = 0
        var retriedRejected = false

        while true {
            var text = ""
            var calls: [EngineToolCall] = []
            var rejected: [String] = []
            for await event in stream(conversation, tools: specs) {
                if Task.isCancelled { return text }
                switch event.kind {
                case .thinking(let t):
                    onEvent(.thinking(t))
                case .text(let t):
                    if text.isEmpty && t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    if trace.firstTextAt == nil { trace.firstTextAt = trace.elapsed }
                    text += t
                    onEvent(.text(t))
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
            if Task.isCancelled || failure != nil { return text }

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
                    if !text.isEmpty { onEvent(.discardText) }
                    continue
                }
                trace.rawText = text
                trace.finishedAt = trace.elapsed
                return Self.withoutToolMarkup(text)
            }

            toolRounds += 1
            conversation.append(EngineMessage(role: .assistant, content: text, toolCalls: calls))
            if !text.isEmpty { onEvent(.discardText) }
            for call in calls {
                let result = await execute(call, overLimit: toolRounds > Self.maxToolRounds, onEvent: onEvent)
                if Task.isCancelled { return "" }
                conversation.append(EngineMessage(role: .tool, content: result, toolCallID: call.id, name: call.name))
            }
            if toolRounds > Self.maxToolRounds + 1 {
                trace.rawText = text
                trace.finishedAt = trace.elapsed
                return Self.withoutToolMarkup(text)
            }
            onEvent(.status("Writing"))
        }
    }

    private func execute(_ call: EngineToolCall, overLimit: Bool, onEvent: (Event) -> Void) async -> String {
        let at = trace.elapsed
        let arguments = ToolArguments(json: call.argumentsJSON)
        let result: String
        if overLimit {
            result = "That's enough research. Answer now with the results you already have."
        } else if let tool = tools.first(where: { $0.spec.name == call.name }) {
            onEvent(.status(tool.status(for: arguments, ledger: ledger)))
            let outcome = await tool.run(arguments, ledger: ledger)
            ledger = outcome.ledger
            result = outcome.text
        } else {
            let names = tools.map(\.spec.name).joined(separator: ", ")
            result = "There's no tool called \(call.name). You can use: \(names)."
        }
        trace.steps.append(.init(name: call.name, arguments: call.argumentsJSON, at: at, result: result))
        return result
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
