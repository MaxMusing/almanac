import Foundation

/// Stand-in used until a model is downloaded and loaded. It can't write answers, but it
/// searches the Library so Almanac is useful from the first minute.
final class MockEngine: InferenceEngine, @unchecked Sendable {
    private(set) var isReady: Bool = true
    private(set) var modelName: String? = nil
    /// It can't read photos; tests set a spec to stand in for a model that can.
    var imageInput: ImageInputSpec? = nil
    /// The photos each pass was sent, oldest turn first, so tests can check the plumbing.
    private(set) var receivedImages: [[EngineImage]] = []
    /// The conversation each pass was sent.
    private(set) var receivedMessages: [[EngineMessage]] = []

    func load(modelDirectory: URL, modelID: String) async throws {
        modelName = modelID
        isReady = true
    }

    func unload() async {
        isReady = false
        modelName = nil
    }

    func stream(
        messages: [EngineMessage],
        tools: [EngineToolSpec]
    ) -> AsyncThrowingStream<EngineStreamEvent, Error> {
        receivedImages.append(messages.flatMap(\.images))
        receivedMessages.append(messages)
        return AsyncThrowingStream { continuation in
            Task {
                let question = messages.last(where: { $0.role == .user })?.content ?? ""
                let toolResult = messages.last.flatMap { $0.role == .tool ? $0.content : nil }

                if toolResult == nil, tools.contains(where: { $0.name == "search" }) {
                    let data = try? JSONSerialization.data(withJSONObject: ["queries": [question]])
                    let args = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    continuation.yield(
                        .init(kind: .toolCalls([.init(id: "library-search", name: "search", argumentsJSON: args)])))
                    continuation.yield(.init(kind: .finished))
                    continuation.finish()
                    return
                }

                let reply: String
                if let toolResult {
                    // Result blocks start "[1] Title (Wikipedia)"; list each title with its marker.
                    let titles = toolResult.components(separatedBy: "\n\n").compactMap { entry -> String? in
                        guard let first = entry.split(separator: "\n").first,
                            let close = first.firstIndex(of: "]"), first.hasPrefix("[")
                        else { return nil }
                        let title = first[first.index(after: close)...]
                            .replacingOccurrences(of: #"\s*\([^)]*\)$"#, with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespaces)
                        return "- \(title) \(first[...close])"
                    }
                    reply =
                        titles.isEmpty
                        ? "Your model is still downloading, and nothing in your Library matched that yet. Try a shorter search."
                        : "Your model is still downloading, so I can't write an answer yet. These articles in your Library match:\n\n"
                            + titles.joined(separator: "\n")
                            + "\n\nOpen one below to read it."
                } else {
                    reply =
                        "Your model is still downloading. As soon as it's ready I'll answer here, and cite your Library when it helps."
                }
                for word in reply.split(separator: " ", omittingEmptySubsequences: false) {
                    continuation.yield(.init(kind: .text(String(word) + " ")))
                    try? await Task.sleep(nanoseconds: 12_000_000)
                }
                continuation.yield(.init(kind: .finished))
                continuation.finish()
            }
        }
    }
}
