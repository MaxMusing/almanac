import Foundation

/// One of the memory tools (`MemoryTools`) in the agent loop.
struct MemoryAgentTool: AgentTool {
    let spec: EngineToolSpec
    let perform: @MainActor (EngineToolCall) -> (result: String, change: MemoryTools.Change?)

    var countsAsResearch: Bool { false }

    func status(for arguments: ToolArguments, ledger: SourceLedger) -> String { "Updating memory" }

    func run(_ arguments: ToolArguments, ledger: SourceLedger) async -> ToolOutcome {
        let call = EngineToolCall(id: "", name: spec.name, argumentsJSON: arguments.json)
        let (result, change) = await perform(call)
        return ToolOutcome(text: result, ledger: ledger, effect: change.map { .memory($0) })
    }

    @MainActor
    static func all(db: Database) -> [MemoryAgentTool] {
        MemoryTools.specs.map { spec in MemoryAgentTool(spec: spec) { MemoryTools.run($0, db: db) } }
    }
}
