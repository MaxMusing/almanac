import Foundation

/// What happened while one answer was written: the tool calls the model made, timings, and
/// the raw model text before citations were resolved. The agent eval (`--agent-eval`)
/// reads it; it also makes a misbehaving answer easy to debug.
struct AnswerTrace: Codable, Sendable {
    struct ToolStep: Codable, Sendable {
        var name: String
        var arguments: String
        /// Seconds after the question was sent.
        var at: Double
        var result: String
        /// Run by the app rather than chosen by the model.
        var forced = false
    }

    var startedAt = Date()
    var steps: [ToolStep] = []
    var rejectedCalls: [String] = []
    var firstTextAt: Double?
    var finishedAt: Double?
    var rawText = ""
    /// Citation markers removed from the answer, e.g. "[7] no such source".
    var droppedCitations: [String] = []

    var elapsed: Double { Date().timeIntervalSince(startedAt) }
}
