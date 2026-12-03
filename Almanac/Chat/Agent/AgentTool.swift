import Foundation

/// A tool the model can call while answering. `AnswerAgent` advertises each tool's spec,
/// shows its status line while it runs, and feeds its text back to the model. Tools that
/// show the model Library articles register them in the `SourceLedger` so they can be cited;
/// other tools pass the ledger through unchanged.
protocol AgentTool: Sendable {
    var spec: EngineToolSpec { get }
    /// Whether a round of calls to this tool counts toward `AnswerAgent.maxToolRounds`.
    /// Bookkeeping tools like memory don't, so they can't crowd out research.
    var countsAsResearch: Bool { get }
    /// The status line while the tool runs, e.g. "Searching Wikipedia for “solar eclipse”".
    func status(for arguments: ToolArguments, ledger: SourceLedger) -> String
    func run(_ arguments: ToolArguments, ledger: SourceLedger) async -> ToolOutcome
}

extension AgentTool {
    var countsAsResearch: Bool { true }
}

struct ToolOutcome: Sendable {
    var text: String
    var ledger: SourceLedger
    /// Something the app shows about the call, beyond its text for the model.
    var effect: ToolEffect? = nil
    /// Pictures that go to the model with the text (scanned pages, `ScannedPages`).
    var images: [EngineImage] = []
}

enum ToolEffect: Sendable, Equatable {
    case memory(MemoryTools.Change)
}

/// A tool call's JSON arguments, read leniently: small models put numbers in strings,
/// a single string where a list is expected, and so on.
struct ToolArguments: Sendable {
    let json: String

    private var object: [String: Any] {
        (json.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func string(_ key: String) -> String? {
        switch object[key] {
        case let s as String: s.trimmingCharacters(in: .whitespacesAndNewlines)
        case let n as NSNumber: n.stringValue
        default: nil
        }
    }

    func strings(_ key: String) -> [String] {
        switch object[key] {
        case let list as [Any]:
            return list.compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
        case let s as String:
            // A JSON list written as a string, or one plain query.
            if let data = s.data(using: .utf8), let list = try? JSONSerialization.jsonObject(with: data) as? [String] {
                return list
            }
            return [s]
        default:
            return []
        }
    }

    /// An integer, also from "2", "[2]" or 2.0.
    func int(_ key: String) -> Int? {
        switch object[key] {
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s.filter(\.isNumber))
        case let list as [Any]: return (list.first as? NSNumber)?.intValue
        default: return nil
        }
    }
}
