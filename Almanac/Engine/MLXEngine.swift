import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM

/// MLX-backed engine. Loads a local model directory downloaded by Almanac and streams
/// answers through the model's own chat template (reasoning and tool calls are parsed by
/// mlx-swift-lm).
final class MLXEngine: InferenceEngine, @unchecked Sendable {
    private(set) var isReady: Bool = false
    private(set) var modelName: String?

    /// Instant beats clever: answers start streaming right away instead of after a long
    /// hidden reasoning pass. Reasoning still renders if a model emits it.
    var enableThinking = false

    private var container: ModelContainer?
    private var pressureSource: DispatchSourceMemoryPressure?

    func load(modelDirectory: URL, modelID: String) async throws {
        await unload()
        let tokenizerLoader = HuggingFaceTokenizerLoader()
        let loaded: ModelContainer
        do {
            loaded = try await LLMModelFactory.shared.loadContainer(
                from: modelDirectory,
                using: tokenizerLoader
            )
        } catch {
            loaded = try await VLMModelFactory.shared.loadContainer(
                from: modelDirectory,
                using: tokenizerLoader
            )
        }
        container = loaded
        modelName = modelID
        isReady = true
        installMemoryPressureHandler()
    }

    func unload() async {
        removeMemoryPressureHandler()
        container = nil
        isReady = false
        modelName = nil
        MLX.Memory.clearCache()
    }

    func stream(
        messages: [EngineMessage],
        tools: [EngineToolSpec]
    ) -> AsyncThrowingStream<EngineStreamEvent, Error> {
        let container = self.container
        let thinking = enableThinking
        return AsyncThrowingStream { continuation in
            let task = Task {
                guard let container else {
                    continuation.yield(.init(kind: .error("The model isn't loaded yet.")))
                    continuation.finish()
                    return
                }
                let system = messages.first(where: { $0.role == .system })?.content
                let history = messages.filter { $0.role != .system }.map(Self.chatMessage)
                let session = ChatSession(
                    container,
                    instructions: system,
                    generateParameters: GenerateParameters(maxTokens: 2048, temperature: 0.6, topP: 0.95),
                    additionalContext: ["enable_thinking": thinking],
                    tools: tools.isEmpty ? nil : tools.map(Self.toolSpec)
                )
                var calls: [EngineToolCall] = []
                do {
                    for try await event in session.streamDetails(to: history) {
                        if Task.isCancelled { break }
                        switch event {
                        case .chunk(let text):
                            continuation.yield(.init(kind: .text(text)))
                        case .reasoning(let text):
                            continuation.yield(.init(kind: .thinking(text)))
                        case .toolCall(let call):
                            calls.append(Self.engineToolCall(call))
                        default:
                            break
                        }
                    }
                    if !calls.isEmpty {
                        continuation.yield(.init(kind: .toolCalls(calls)))
                    }
                    continuation.yield(.init(kind: .finished))
                    continuation.finish()
                } catch {
                    continuation.yield(.init(kind: .error(error.localizedDescription)))
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func complete(messages: [EngineMessage], maxTokens: Int) -> Task<String, Error> {
        let container = self.container
        return Task.detached(priority: .utility) {
            guard let container else { throw CancellationError() }
            let session = ChatSession(
                container,
                instructions: messages.first(where: { $0.role == .system })?.content,
                generateParameters: GenerateParameters(maxTokens: maxTokens, temperature: 0.3, topP: 0.9),
                additionalContext: ["enable_thinking": false]
            )
            var text = ""
            for try await event in session.streamDetails(
                to: messages.filter { $0.role != .system }.map(Self.chatMessage))
            {
                try Task.checkCancellation()
                if case .chunk(let chunk) = event { text += chunk }
            }
            return text
        }
    }

    private static func chatMessage(_ m: EngineMessage) -> Chat.Message {
        switch m.role {
        case .system:
            return .system(m.content)
        case .user:
            return .user(m.content)
        case .assistant:
            let calls = m.toolCalls.map { call in
                ToolCall(
                    function: .init(name: call.name, arguments: arguments(call.argumentsJSON)),
                    id: call.id)
            }
            return .assistant(m.content, toolCalls: calls.isEmpty ? nil : calls)
        case .tool:
            return .tool(m.content, id: m.toolCallID, name: m.name)
        }
    }

    private static func arguments(_ json: String) -> [String: any Sendable] {
        guard let data = json.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return sendable(obj) as? [String: any Sendable] ?? [:]
    }

    private static func sendable(_ value: Any) -> any Sendable {
        switch value {
        case let d as [String: Any]: return d.mapValues { sendable($0) } as [String: any Sendable]
        case let a as [Any]: return a.map { sendable($0) } as [any Sendable]
        case let s as String: return s
        case let n as NSNumber: return n.doubleValue
        default: return String(describing: value)
        }
    }

    private static func toolSpec(_ spec: EngineToolSpec) -> ToolSpec {
        [
            "type": "function",
            "function": [
                "name": spec.name,
                "description": spec.description,
                "parameters": sendable(spec.parametersJSONSchema),
            ] as [String: any Sendable],
        ]
    }

    private static func engineToolCall(_ call: ToolCall) -> EngineToolCall {
        let args = call.function.arguments.mapValues { $0.anyValue }
        let data = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
        return EngineToolCall(
            id: call.id ?? UUID().uuidString, name: call.function.name,
            argumentsJSON: String(data: data, encoding: .utf8) ?? "{}")
    }

    private func installMemoryPressureHandler() {
        removeMemoryPressureHandler()
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { await self?.unload() }
        }
        source.resume()
        pressureSource = source
    }

    private func removeMemoryPressureHandler() {
        pressureSource?.cancel()
        pressureSource = nil
    }
}
