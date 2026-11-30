import Foundation

/// Short chat titles written by the model after the first answer, like ChatGPT's. Until then a
/// thread shows the start of the first question (`ChatController.title(from:)`).
enum ChatTitle {
    static let maxTokens = 24

    /// One short exchange, so the title costs a fraction of a second of prefill.
    static func prompt(question: String, answer: String) -> [EngineMessage] {
        [
            EngineMessage(
                role: .system,
                content: """
                    You name chats. Reply with only a title of 2 to 6 words that says what the chat \
                    is about, in sentence case. No quotes, no emoji, no punctuation at the end.
                    """),
            EngineMessage(
                role: .user,
                content: """
                    Question: \(clip(question, 400))

                    Answer: \(clip(answer, 600))

                    Title:
                    """),
        ]
    }

    /// The model's reply as a title, or nil if it isn't usable.
    static func clean(_ raw: String) -> String? {
        var text = raw.replacingOccurrences(
            of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
        guard
            let line = text.split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { !$0.isEmpty })
        else { return nil }
        text = line.replacingOccurrences(
            of: #"^(title|chat title)\s*:\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"[*_#`]+"#, with: "", options: .regularExpression)
        let edges = CharacterSet(charactersIn: "\"'“”‘’«»").union(.whitespaces)
        let trailing = CharacterSet(charactersIn: ".!?,;:…").union(edges)
        var title = text.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        title = title.trimmingCharacters(in: edges)
        while let last = title.unicodeScalars.last, trailing.contains(last) {
            title.unicodeScalars.removeLast()
        }
        guard !title.isEmpty, title.count <= 60 else { return nil }
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "…"
    }
}
