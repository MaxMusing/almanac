import Foundation

struct EngineMessage: Sendable, Equatable {
    enum Role: String, Sendable { case system, user, assistant, tool }
    var role: Role
    var content: String
    var toolCallID: String? = nil
    var name: String? = nil
    /// Tool calls the assistant made in this turn (assistant messages only).
    var toolCalls: [EngineToolCall] = []
    /// Photos the user attached to this turn (user messages), or pictures of scanned pages a
    /// tool showed the model (tool messages, `ScannedPages`).
    var images: [EngineImage] = []
}

/// A photo for the model: a local file Almanac has already downscaled (`ImagePreparer`).
struct EngineImage: Sendable, Equatable, Hashable {
    var url: URL
    /// Its size in pixels, for counting the vision tokens it costs.
    var width: Int
    var height: Int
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
    /// Rendering the chat template, tokenizing, and preparing the cache, before any prefill.
    var setupSeconds: Double? = nil
}

protocol InferenceEngine: AnyObject {
    var isReady: Bool { get }
    var modelName: String? { get }
    /// How big a photo the loaded model can read; nil when it can't read photos at all.
    var imageInput: ImageInputSpec? { get }
    func load(modelDirectory: URL, modelID: String) async throws
    func unload() async
    func stream(
        messages: [EngineMessage],
        tools: [EngineToolSpec]
    ) -> AsyncThrowingStream<EngineStreamEvent, Error>
    /// A short, non-streaming reply with thinking off and no tools, for chores like chat titles.
    func complete(messages: [EngineMessage], maxTokens: Int) -> Task<String, Error>
    /// Gets ready for prompts that start with `messages` (the system prompt) and `tools`, in
    /// the background, so the next question doesn't wait for them.
    func prewarm(messages: [EngineMessage], tools: [EngineToolSpec])
    /// Returns once no generation is running, including background ones like titles.
    nonisolated(nonsending) func idle() async
}

extension InferenceEngine {
    var imageInput: ImageInputSpec? { nil }

    func prewarm(messages: [EngineMessage], tools: [EngineToolSpec]) {}
    nonisolated(nonsending) func idle() async {}

    func complete(messages: [EngineMessage], maxTokens: Int) -> Task<String, Error> {
        Task { throw CancellationError() }
    }
}

struct EngineToolSpec: @unchecked Sendable {
    var name: String
    var description: String
    var parametersJSONSchema: [String: Any]
}
