import Foundation

extension Notification.Name {
    /// Memory facts were added, changed or removed, by the model or in Settings.
    static let memoryDidChange = Notification.Name("AlmanacMemoryDidChange")
}

/// Tools that let the model list, add, update and delete what Almanac remembers about the user.
/// They run in the same agent loop as the Library's search and read.
enum MemoryTools {
    enum Change: Equatable { case added, updated, removed }

    static let list = "memory_list"
    static let add = "memory_add"
    static let update = "memory_update"
    static let delete = "memory_delete"

    static func handles(_ name: String) -> Bool { [list, add, update, delete].contains(name) }

    static let specs: [EngineToolSpec] = [
        EngineToolSpec(
            name: list,
            description:
                "List everything Almanac remembers about the user, with ids. Rarely needed: the system prompt already lists it.",
            parametersJSONSchema: ["type": "object", "properties": [String: Any]()]),
        EngineToolSpec(
            name: add,
            description:
                "Remember a lasting fact or preference about the user. Write one short sentence in the user's voice, like \"I'm vegetarian.\"",
            parametersJSONSchema: [
                "type": "object",
                "properties": ["text": ["type": "string", "description": "The fact to remember."]],
                "required": ["text"],
            ]),
        EngineToolSpec(
            name: update,
            description: "Rewrite a remembered fact that has changed or was wrong.",
            parametersJSONSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The fact's id from memory."],
                    "text": ["type": "string", "description": "The corrected fact."],
                ],
                "required": ["id", "text"],
            ]),
        EngineToolSpec(
            name: delete,
            description: "Forget a remembered fact.",
            parametersJSONSchema: [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "The fact's id from memory."]],
                "required": ["id"],
            ]),
    ]

    /// The system prompt's memory section: when to use the tools, then what's remembered.
    static func prompt(facts: [MemoryFact]) -> String {
        var text = """
            You can remember things about the user across chats with the memory tools. Use memory_add \
            when the user shares a lasting fact or preference about themselves (where they live, their \
            household, diet, health conditions, the units they use) or asks you to remember something. \
            Use memory_update when a remembered fact changes, and memory_delete when they ask you to \
            forget something. Don't save one-off requests, facts from the Library, or anything \
            sensitive they didn't ask you to keep. Everything you remember is listed below, so you \
            don't need memory_list to check. After a memory change, go straight on with the answer; \
            the app shows the user that memory changed.
            """
        if facts.isEmpty {
            text += "\n\nYou don't remember anything about the user yet."
        } else {
            text += "\n\nWhat you remember about the user:\n"
            text += facts.map { "- \($0.text) (id: \(shortID($0)))" }.joined(separator: "\n")
        }
        return text
    }

    /// "Saved to memory" when an answer only added facts, "Updated memory" for anything else.
    static func note(for changes: [Change]) -> String? {
        guard !changes.isEmpty else { return nil }
        return changes.allSatisfy { $0 == .added } ? "Saved to memory" : "Updated memory"
    }

    /// Short, stable ids keep the prompt small and are easy for a small model to copy.
    static func shortID(_ fact: MemoryFact) -> String {
        String(fact.id.lowercased().prefix(6))
    }

    /// Runs one memory tool call. Returns the result for the model and what changed, if anything.
    @MainActor
    static func run(_ call: EngineToolCall, db: Database) -> (result: String, change: Change?) {
        let args =
            call.argumentsJSON.data(using: .utf8).flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            } ?? [:]
        let text = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = (args["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let facts = (try? db.memoryFacts()) ?? []

        let outcome: (String, Change?)
        switch call.name {
        case list:
            outcome = (facts.isEmpty ? "Nothing is remembered yet." : listing(facts), nil)
        case add:
            if text.isEmpty {
                outcome = ("Nothing saved: the fact was empty.", nil)
            } else if let same = facts.first(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) {
                outcome = ("Already remembered (id: \(shortID(same))).", nil)
            } else if let fact = try? db.addMemoryFact(text) {
                outcome = ("Saved (id: \(shortID(fact))): \(fact.text)", .added)
            } else {
                outcome = ("Couldn't save that.", nil)
            }
        case update:
            if let fact = find(id, in: facts), !text.isEmpty, (try? db.updateMemoryFact(id: fact.id, text: text)) == true {
                outcome = ("Updated (id: \(shortID(fact))): \(text)", .updated)
            } else {
                outcome = ("No remembered fact has the id “\(id)”. Remembered facts:\n\(listing(facts))", nil)
            }
        case delete:
            if let fact = find(id, in: facts), (try? db.deleteMemoryFact(id: fact.id)) == true {
                outcome = ("Forgot: \(fact.text)", .removed)
            } else {
                outcome = ("No remembered fact has the id “\(id)”. Remembered facts:\n\(listing(facts))", nil)
            }
        default:
            outcome = ("Unknown tool.", nil)
        }
        if outcome.1 != nil {
            NotificationCenter.default.post(name: .memoryDidChange, object: nil)
        }
        return outcome
    }

    private static func listing(_ facts: [MemoryFact]) -> String {
        facts.isEmpty ? "(none)" : facts.map { "- \($0.text) (id: \(shortID($0)))" }.joined(separator: "\n")
    }

    /// Matches the short id, the full id, or (from models that pass it instead) the fact's text.
    static func find(_ id: String, in facts: [MemoryFact]) -> MemoryFact? {
        let key = id.lowercased()
        guard !key.isEmpty else { return nil }
        return facts.first { shortID($0) == key || $0.id.lowercased() == key }
            ?? facts.first { $0.text.caseInsensitiveCompare(id) == .orderedSame }
    }
}
