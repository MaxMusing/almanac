import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM

/// MLX-backed engine. Loads a local model directory downloaded by Almanac.
final class MLXEngine: InferenceEngine, @unchecked Sendable {
    private(set) var isReady: Bool = false
    private(set) var modelName: String?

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
        MLX.GPU.clearCache()
    }

    func stream(
        messages: [EngineMessage],
        tools: [EngineToolSpec]
    ) -> AsyncThrowingStream<EngineStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    guard let container else {
                        let mock = MockEngine()
                        for try await event in mock.stream(messages: messages, tools: tools) {
                            continuation.yield(event)
                        }
                        continuation.finish()
                        return
                    }

                    let session = ChatSession(container)
                    let prompt = Self.renderPrompt(messages: messages, tools: tools)
                    var thinkingOpen = false
                    var buffer = ""

                    for try await chunk in session.streamResponse(to: prompt) {
                        buffer += chunk
                        if chunk.contains("<think>") || buffer.contains("<think>") {
                            thinkingOpen = true
                        }
                        if thinkingOpen {
                            continuation.yield(.init(kind: .thinking(chunk)))
                            if buffer.contains("</think>") {
                                thinkingOpen = false
                            }
                            continue
                        }
                        if buffer.contains("<tool_call>") && buffer.contains("</tool_call>") {
                            if let call = Self.parseToolCall(from: buffer) {
                                continuation.yield(.init(kind: .toolCalls([call])))
                                continuation.yield(.init(kind: .finished))
                                continuation.finish()
                                return
                            }
                        }
                        continuation.yield(.init(kind: .text(chunk)))
                    }
                    if let call = Self.parseToolCall(from: buffer) {
                        continuation.yield(.init(kind: .toolCalls([call])))
                    }
                    continuation.yield(.init(kind: .finished))
                    continuation.finish()
                } catch {
                    continuation.yield(.init(kind: .error(String(describing: error))))
                    continuation.finish()
                }
            }
        }
    }

    private static func renderPrompt(messages: [EngineMessage], tools: [EngineToolSpec]) -> String {
        var parts: [String] = []
        if !tools.isEmpty {
            let toolDesc = tools.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
            parts.append(
                """
                You can call tools by emitting:
                <tool_call>{"name":"search","arguments":{"queries":["..."]}}</tool_call>
                Available tools:
                \(toolDesc)
                Prefer search for facts, doses, procedures. Cite sources. If the Library has no answer, say so.
                """
            )
        }
        for m in messages {
            parts.append("\(m.role.rawValue.uppercased()): \(m.content)")
        }
        parts.append("ASSISTANT:")
        return parts.joined(separator: "\n\n")
    }

    private static func parseToolCall(from text: String) -> EngineToolCall? {
        guard let start = text.range(of: "<tool_call>"),
            let end = text.range(of: "</tool_call>")
        else { return nil }
        let json = String(text[start.upperBound..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = json.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let name = obj["name"] as? String
        else { return nil }
        let args = obj["arguments"] ?? obj["parameters"] ?? [String: Any]()
        let argsData = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
        let argsJSON = String(data: argsData, encoding: .utf8) ?? "{}"
        return EngineToolCall(id: UUID().uuidString, name: name, argumentsJSON: argsJSON)
    }

    private func installMemoryPressureHandler() {
        removeMemoryPressureHandler()
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main)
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
