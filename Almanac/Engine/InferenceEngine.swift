import Foundation

struct EngineMessage: Sendable, Equatable {
    enum Role: String, Sendable { case system, user, assistant, tool }
    var role: Role
    var content: String
    var toolCallID: String? = nil
    var name: String? = nil
    /// Tool calls the assistant made in this turn (assistant messages only).
    var toolCalls: [EngineToolCall] = []
}

struct EngineToolCall: Sendable, Identifiable, Equatable {
    var id: String
    var name: String
    var argumentsJSON: String
}

struct EngineStreamEvent: Sendable {
    enum Kind: Sendable {
        case thinking(String)
        case text(String)
        case toolCalls([EngineToolCall])
        /// Tool-call markup the parser couldn't turn into a valid call.
        case rejectedToolCall(String)
        /// Prompt and generation sizes for one model pass.
        case usage(EngineUsage)
        case finished
        case error(String)
    }
    var kind: Kind
}

struct EngineUsage: Codable, Sendable {
    var promptTokens: Int
    var promptSeconds: Double
    var generatedTokens: Int
    var generateSeconds: Double
    /// Generated tokens spent inside a thinking block, when the model reports them.
    var reasoningTokens: Int? = nil
    /// Prompt tokens that came from a cached prefix and weren't prefilled.
    var cachedPromptTokens: Int? = nil
}

protocol InferenceEngine: AnyObject {
    var isReady: Bool { get }
    var modelName: String? { get }
    func load(modelDirectory: URL, modelID: String) async throws
    func unload() async
    func stream(
        messages: [EngineMessage],
        tools: [EngineToolSpec]
    ) -> AsyncThrowingStream<EngineStreamEvent, Error>
    /// A short, non-streaming reply with thinking off and no tools, for chores like chat titles.
    func complete(messages: [EngineMessage], maxTokens: Int) -> Task<String, Error>
}

extension InferenceEngine {
    func complete(messages: [EngineMessage], maxTokens: Int) -> Task<String, Error> {
        Task { throw CancellationError() }
    }
}

struct EngineToolSpec: @unchecked Sendable {
    var name: String
    var description: String
    var parametersJSONSchema: [String: Any]
}
