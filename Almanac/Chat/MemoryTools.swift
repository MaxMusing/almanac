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

    /// Longest fact kept, in characters.
    static let maxFactLength = 300
    /// Most facts remembered; the system prompt lists them all.
    static let maxFacts = 100

    /// A fact as one plain line: whitespace and line breaks become single spaces, control and
    /// invisible formatting characters (bidi overrides, zero-width marks) go, and it's cut to
    /// `maxFactLength` characters. Keeps a fact from adding lines of its own to the system prompt.
    static func clean(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = !scalars.isEmpty
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format: continue
            default: break
            }
            if pendingSpace {
                scalars.append(" ")
                pendingSpace = false
            }
            scalars.append(scalar)
        }
        return String(String(scalars).prefix(maxFactLength)).trimmingCharacters(in: .whitespaces)
    }

    /// Why `text` (already cleaned) can't be added to `facts`, or nil when it can.
    static func refusal(adding text: String, to facts: [MemoryFact]) -> String? {
        if text.isEmpty { return "Nothing saved: the fact was empty." }
        if let same = facts.first(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) {
            return "Already remembered (id: \(shortID(same)))."
        }
        if facts.count >= maxFacts { return "Memory is full, so nothing was saved. Change a fact with replaces, or delete one." }
        return nil
    }

    /// The system prompt lists every fact, so there's no tool to list them, and `memory_add` with
    /// `replaces` stands in for `memory_update` to keep the prompt short.
    static let specs: [EngineToolSpec] = [
        EngineToolSpec(
            name: add,
            description: "Remember a lasting fact about the user, in their voice, like \"I'm vegetarian.\"",
            parametersJSONSchema: [
                "type": "object",
                "properties": [
                    "text": ["type": "string"],
                    "replaces": ["type": "string", "description": "Id of the fact it changes"],
                ],
                "required": ["text"],
            ]),
        EngineToolSpec(
            name: delete,
            description: "Forget a remembered fact.",
            parametersJSONSchema: [
                "type": "object",
                "properties": ["id": ["type": "string"]],
                "required": ["id"],
            ]),
    ]

    /// The system prompt's memory section: when to use the tools, then what's remembered.
    static func prompt(facts: [MemoryFact]) -> String {
        var text = """
            Call memory_add when the user shares a lasting fact about themselves (home, household, diet, \
            health, units) or asks you to remember something, with replaces when it changes a fact \
            below, and memory_delete when they ask you to forget one. Don't save one-off requests or \
            Library facts. Then go on with the answer.
            """
        if facts.isEmpty {
            text += "\n\nYou don't remember anything about the user yet."
        } else {
            text += "\n\nWhat you remember about the user:\n"
            text += facts.map { "- \(clean($0.text)) (id: \(shortID($0)))" }.joined(separator: "\n")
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
        let text = clean(args["text"] as? String ?? "")
        let id = (args["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let replaces = (args["replaces"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let facts = (try? db.memoryFacts()) ?? []
        let name = call.name == add && find(replaces, in: facts) != nil ? update : call.name

        let outcome: (String, Change?)
        switch name {
        case list:
            outcome = (facts.isEmpty ? "Nothing is remembered yet." : listing(facts), nil)
        case add:
            if let refusal = refusal(adding: text, to: facts) {
                outcome = (refusal, nil)
            } else if let fact = try? db.addMemoryFact(text) {
                outcome = ("Saved (id: \(shortID(fact))): \(fact.text)", .added)
            } else {
                outcome = ("Couldn't save that.", nil)
            }
        case update:
            let id = replaces.isEmpty ? id : replaces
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
        facts.isEmpty ? "(none)" : facts.map { "- \(clean($0.text)) (id: \(shortID($0)))" }.joined(separator: "\n")
    }

    /// Matches the short id, the full id, or (from models that pass it instead) the fact's text.
    static func find(_ id: String, in facts: [MemoryFact]) -> MemoryFact? {
        let key = id.lowercased()
        guard !key.isEmpty else { return nil }
        return facts.first { shortID($0) == key || $0.id.lowercased() == key }
            ?? facts.first { $0.text.caseInsensitiveCompare(id) == .orderedSame }
    }
}
