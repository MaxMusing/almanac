import Foundation

final class MockEngine: InferenceEngine, @unchecked Sendable {
    private(set) var isReady: Bool = true
    private(set) var modelName: String? = "Mock"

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
        AsyncThrowingStream { continuation in
            Task {
                let last = messages.last(where: { $0.role == .user })?.content ?? ""
                let lower = last.lowercased()
                let wantsFacts =
                    tools.contains(where: { $0.name == "search" })
                    && (lower.contains("how") || lower.contains("what") || lower.contains("bleach")
                        || lower.contains("water") || lower.contains("who")
                        || lower.contains("ray charles") || lower.contains("wiki"))

                if wantsFacts {
                    continuation.yield(
                        .init(kind: .thinking("Searching the Library…"))
                    )
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    let escaped = last.replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "\"", with: "\\\"")
                    let args = "{\"queries\":[\"\(escaped)\"]}"
                    continuation.yield(
                        .init(
                            kind: .toolCalls([
                                .init(id: "call_search", name: "search", argumentsJSON: args)
                            ])
                        )
                    )
                    continuation.yield(.init(kind: .finished))
                    continuation.finish()
                    return
                }

                // Follow-up after tool results
                if messages.contains(where: { $0.role == .tool }) {
                    let toolText = messages.last(where: { $0.role == .tool })?.content ?? ""
                    let reply: String
                    if toolText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        reply =
                            "I searched the Library but didn't find a matching article. Here's a careful general answer, and you should verify before relying on it for safety-critical steps."
                    } else {
                        reply = """
                        Based on your Library:

                        \(String(toolText.prefix(1200)))

                        Use the citation chips to open the full article.
                        """
                    }
                    for chunk in stride(from: 0, to: reply.count, by: 24) {
                        let start = reply.index(reply.startIndex, offsetBy: chunk)
                        let end = reply.index(
                            start, offsetBy: min(24, reply.distance(from: start, to: reply.endIndex)),
                            limitedBy: reply.endIndex) ?? reply.endIndex
                        continuation.yield(.init(kind: .text(String(reply[start..<end]))))
                        try? await Task.sleep(nanoseconds: 20_000_000)
                    }
                    continuation.yield(.init(kind: .finished))
                    continuation.finish()
                    return
                }

                let reply =
                    "Almanac is ready. Ask anything — when your Library is installed I'll cite sources under the answer."
                for word in reply.split(separator: " ") {
                    continuation.yield(.init(kind: .text(String(word) + " ")))
                    try? await Task.sleep(nanoseconds: 25_000_000)
                }
                continuation.yield(.init(kind: .finished))
                continuation.finish()
            }
        }
    }
}
