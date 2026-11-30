import AppKit
import SwiftUI

/// The screens the UI tour visits, with the demo data each one needs.
@MainActor
enum TourScript {
    static var steps: [UITour.Step] {
        [
            .init(name: "01-onboarding-model") { app in
                app.prefs.prefs.onboardingComplete = false
                app.onboardingStep = 1
            },
            .init(name: "02-onboarding-library") { app in
                app.onboardingStep = 2
            },
            .init(name: "03-chat-empty") { app in
                app.prefs.prefs.onboardingComplete = true
                seedThreads(app.chat)
                app.chat.newChat()
            },
            .init(name: "04-chat-answer") { app in
                app.chat.messages = demoConversation(threadID: app.chat.selectedThreadID ?? "demo")
            },
            .init(name: "05-reader", settle: 1.6) { app in
                if let c = firstRealCitation(app) { app.chat.openCitation(c) }
            },
            .init(name: "06-settings", window: .settings) { app in
                app.chat.readerVisible = false
                app.showSettings = true
            },
        ]
    }

    static func reset(_ app: AppState) async {
        app.showSettings = false
        app.chat.readerVisible = false
        try? await Task.sleep(for: .seconds(0.4))
    }

    static func seedThreads(_ chat: ChatController) {
        guard (try? chat.db.allThreads().count) ?? 0 <= 1 else { return }
        let titles = [
            "Purifying water with bleach", "Fixing a leaking tap", "Treating a minor burn",
            "Saving tomato seeds", "How vaccines train the immune system",
        ]
        for title in titles {
            _ = try? chat.db.createThread(title: title)
        }
        chat.reloadThreads()
    }

    static func firstRealCitation(_ app: AppState) -> Citation? {
        let hit = app.library.searchAttributed("Water", limit: 1).first
        guard let hit else { return nil }
        return Citation(
            id: "tour", index: 1, title: hit.title, path: hit.path, archiveID: hit.archiveID,
            snippet: hit.snippet)
    }

    static func demoConversation(threadID: String) -> [ChatMessage] {
        [
            ChatMessage(
                id: "tour-u1", threadID: threadID, role: .user,
                content: "How much bleach do I need to make water safe to drink?",
                createdAt: Date(), thinking: nil, thinkingDuration: nil, citations: [],
                isStreaming: false),
            ChatMessage(
                id: "tour-a1", threadID: threadID, role: .assistant,
                content: demoAnswer,
                createdAt: Date(), thinking: nil, thinkingDuration: 4, citations: demoCitations,
                isStreaming: false),
        ]
    }

    static let demoCitations: [Citation] = [
        Citation(
            id: "c1", index: 1, title: "Water chlorination", path: "A/Water_chlorination",
            archiveID: "demo", snippet: nil),
        Citation(
            id: "c2", index: 2, title: "Portable water purification",
            path: "A/Portable_water_purification", archiveID: "demo", snippet: nil),
    ]

    static let demoAnswer = """
        For clear water and regular unscented household bleach (5–6% sodium hypochlorite), use **2 drops per litre** [1].

        ### How to do it
        1. Filter cloudy water through a clean cloth first, or let it settle.
        2. Add the bleach, stir, and wait **30 minutes** before drinking.
        3. The water should have a faint chlorine smell. If it doesn't, repeat the dose and wait another 15 minutes [2].

        | Water | Bleach per litre | Wait |
        |---|---|---|
        | Clear | 2 drops | 30 min |
        | Cloudy or very cold | 4 drops | 60 min |

        > Don't use scented, colour-safe, or "splash-less" bleach.

        Boiling for one minute is the most reliable option if you have fuel.
        """
}
