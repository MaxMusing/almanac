import AppKit
import SwiftUI
import WebKit

/// The screens the UI tour visits, with the demo data each one needs.
@MainActor
enum TourScript {
    static var steps: [UITour.Step] {
        var steps: [UITour.Step] = [
            .init(name: "01-onboarding-model") { app in
                app.prefs.prefs.onboardingComplete = false
                app.onboardingStep = 1
            },
            .init(name: "02-onboarding-library") { app in
                app.setExpanded([])
                app.customizingLibrary = false
                app.onboardingStep = 2
            },
            .init(name: "02b-onboarding-languages") { app in
                app.customizingLibrary = true
                app.setExpanded([ShowMoreList.onboardingLanguages])
            },
            .init(name: "02c-onboarding-maps", settle: 1.0) { app in
                app.customizingLibrary = true
                app.setExpanded([ShowMoreList.onboardingMaps])
            },
            .init(name: "03-chat-empty") { app in
                app.setExpanded([])
                app.prefs.prefs.onboardingComplete = true
                app.prefs.prefs.activeModelID = app.catalog.models.first { app.installedDirectory(for: $0) != nil }?.id
                app.chat.modelStatus = .ready(name: "Qwen3.5 9B")
                seed(app)
                app.chat.newChat()
            },
            // Another three from the pool, from a fixed seed so the screenshot holds still.
            .init(name: "03b-chat-empty-other-prompts") { app in
                chatReady(app)
                app.chat.newChat()
                var generator = SeededGenerator(seed: 3)
                app.chat.starters = StarterPrompts.pick(count: 3, using: &generator)
            },
            // The three longest prompts in the smallest window: each must still fit on one line.
            .init(name: "03c-chat-empty-longest-prompts", settle: 1.0) { app in
                chatReady(app)
                app.chat.newChat()
                app.chat.starters = Array(StarterPrompts.longest.prefix(3))
                resizeMainWindow(NSSize(width: 760, height: 560))
            },
            .init(name: "04-chat-streaming") { app in
                resizeMainWindow(UITour.windowSize)
                select(app, title: bleachTitle)
                var messages = app.chat.messages
                if var last = messages.popLast() {
                    last.content = String(demoAnswer.prefix(330))
                    last.isStreaming = true
                    last.citations = []
                    messages.append(last)
                }
                app.chat.messages = messages
                app.chat.isGenerating = true
                app.chat.statusLine = nil
            },
            .init(name: "05-chat-searching") { app in
                var messages = app.chat.messages
                if var last = messages.popLast() {
                    last.content = ""
                    messages.append(last)
                }
                app.chat.messages = messages
                app.chat.statusLine = "Searching Wikipedia for “bleach water disinfection”"
            },
            .init(name: "06-chat-answer") { app in
                app.chat.isGenerating = false
                app.chat.statusLine = nil
                app.chat.loadMessages(threadID: app.chat.selectedThreadID ?? "")
            },
            .init(name: "07-reader", settle: 1.8) { app in
                if let c = app.chat.messages.last?.citations.first { app.chat.openCitation(c) }
            },
            .init(name: "08-library-browse", settle: 1.0) { app in
                app.chat.openLibrary()
            },
        ]
        steps += LibraryTour.steps
        steps += [
            .init(name: "09-search-palette") { app in
                app.chat.readerVisible = false
                app.chat.showThreadSearch = true
            },
            .init(name: "09b-memory-note") { app in
                app.chat.showThreadSearch = false
                if let i = app.chat.messages.lastIndex(where: { $0.role == .assistant }) {
                    app.chat.messages[i].memoryNote = MemoryTools.note(for: [.added])
                }
            },
            .init(name: "09c-editing") { app in
                app.chat.editingMessageID = app.chat.messages.first?.id
            },
            .init(name: "10-error") { app in
                app.chat.editingMessageID = nil
                app.chat.showThreadSearch = false
                select(app, title: errorTitle)
                app.chat.generationError = "The model ran out of memory. Close other apps and try again."
            },
            .init(name: "11-downloading") { app in
                app.chat.generationError = nil
                app.chat.newChat()
                fakeDownloads(app, failed: false)
            },
            .init(name: "12-download-failed") { app in
                fakeDownloads(app, failed: true)
            },
            .init(name: "12a-model-loading") { app in
                app.downloads.groups = []
                app.chat.modelStatus = .loading(name: "Qwen3.6 35B-A3B")
            },
            .init(name: "12b-model-repairing") { app in
                app.downloads.groups = []
                app.chat.modelStatus = .repairing(name: "Qwen3.6 35B-A3B")
            },
            .init(name: "12c-model-load-failed") { app in
                app.chat.modelStatus = .failed(name: "Qwen3.6 35B-A3B", message: AppState.damagedModelMessage)
            },
            // Settings is a dialog over the main window; each section in turn.
            .init(name: "13-settings-models") { app in
                app.downloads.groups = []
                app.chat.modelStatus = .ready(name: "Qwen3.5 9B")
                app.openSettings(.models)
            },
            .init(name: "14-settings-library") { app in
                app.settings.select(.library)
            },
            .init(name: "14b-settings-languages") { app in
                app.setExpanded([ShowMoreList.settingsLanguages])
            },
            .init(name: "14c-settings-maps", settle: 1.0) { app in
                app.settings.select(.maps)
                app.setExpanded([ShowMoreList.settingsMaps])
            },
            .init(name: "15-settings-memory") { app in
                app.setExpanded([])
                app.settings.select(.memory)
            },
            // A Debug build: version and build, the button disabled.
            .init(name: "15b-settings-updates") { app in
                app.settings.select(.updates)
            },
            // What a release build shows after a check.
            .init(name: "15c-settings-updates-checked") { app in
                app.updater.simulate(UpdateStatus(isAvailable: true, result: .upToDate, lastChecked: Date().addingTimeInterval(-5 * 60)))
            },
            .init(name: "15d-settings-updates-checking") { app in
                app.updater.simulate(UpdateStatus(isAvailable: true, isChecking: true, lastChecked: Date().addingTimeInterval(-5 * 60)))
            },
            .init(name: "15e-settings-about") { app in
                app.updater.simulate(nil)
                app.settings.select(.about)
            },
            .init(name: "15f-settings-acknowledgements", settle: 1.0) { app in
                app.settings.open(.acknowledgements)
            },
            // The smallest window: the panel shrinks to fit and its content scrolls.
            .init(name: "15g-settings-small-window", settle: 1.0) { app in
                app.settings.select(.library)
                resizeMainWindow(NSSize(width: 760, height: 560))
            },
            .init(name: "16-settings-downloading") { app in
                resizeMainWindow(UITour.windowSize)
                app.settings.select(.models)
                fakeDownloads(app, failed: false)
            },
            // The map itself, to check that hosted packs render: whatever packs the tour data root has.
            .init(name: "17-map-toronto", settle: 6.0) { app in
                closeSettings(app)
                app.downloads.groups = []
                chatReady(app)
                await showMap(app, lon: -79.3832, lat: 43.6532, zoom: 13)
            },
            .init(name: "17b-map-world", settle: 6.0) { app in
                chatReady(app)
                await showMap(app, lon: 0, lat: 25, zoom: 3)
            },
            .init(name: "30-settings-download-paused") { app in
                app.chat.libraryOpen = false
                app.downloads.groups = [pausedWikipedia(app)]
                app.openSettings(.library)
            },
            .init(name: "31-sidebar-download-paused") { app in
                closeSettings(app)
                app.chat.modelStatus = .ready(name: "Qwen3.5 9B")
                app.downloads.groups = [pausedWikipedia(app)]
            },
            .init(name: "32-sidebar-waiting-for-connection") { app in
                var wiki = pausedWikipedia(app)
                wiki.state = .waiting
                wiki.note = "Waiting for connection"
                app.downloads.groups = [wiki]
            },
            .init(name: "33-download-damaged") { app in
                var wiki = pausedWikipedia(app)
                wiki.state = .failed
                wiki.error = DownloadManager.describe(DownloadFailure.damaged)
                app.downloads.groups = [wiki]
            },
            .init(name: "34-onboarding-model-too-big") { app in
                app.downloads.groups = []
                SystemMemory.simulatedGB = 16
                expandOtherModels = true
                app.prefs.prefs.onboardingComplete = false
                app.onboardingStep = 1
            },
            .init(name: "35-settings-model-too-big") { app in
                expandOtherModels = false
                app.prefs.prefs.onboardingComplete = true
                app.openSettings(.models)
            },
            // The recommended Library at three amounts of free space (nothing downloads), then
            // Customize with the recommendation checked.
            .init(name: "36-onboarding-recommended") { app in
                onboardingLibrary(app, freeGB: 1_000)
            },
            // Wikipedia skipped: not even the summaries fit (English, 16 GB Mac).
            .init(name: "37-onboarding-recommended-tight") { app in
                onboardingLibrary(app, freeGB: 70)
            },
            .init(name: "38-onboarding-not-enough-space") { app in
                onboardingLibrary(app, freeGB: 54)
            },
            .init(name: "39-onboarding-customize", settle: 1.0) { app in
                onboardingLibrary(app, freeGB: 300)
                try? await Task.sleep(for: .seconds(0.3))
                app.customizingLibrary = true
            },
            // Wikipedia's summaries: text only doesn't fit yet (English, 16 GB Mac).
            .init(name: "40-onboarding-recommended-summaries") { app in
                onboardingLibrary(app, freeGB: 120)
            },
            .init(name: "40b-onboarding-customize-summaries", settle: 1.0) { app in
                onboardingLibrary(app, freeGB: 120)
                try? await Task.sleep(for: .seconds(0.3))
                app.customizingLibrary = true
            },
        ]
        steps += prelaunchSteps
        if let question = UITour.e2eQuestion {
            steps.append(
                .init(name: "20-e2e-answer", settle: 0.8) { app in
                    closeSettings(app)
                    SystemMemory.simulatedGB = nil
                    app.downloads.groups = []
                    await runE2E(app, question: question)
                })
            steps.append(
                .init(name: "21-e2e-reader", settle: 2.0) { app in
                    if let c = app.chat.messages.last?.citations.first { app.chat.openCitation(c) }
                })
        }
        return steps
    }

    /// Acknowledgements (Help › Acknowledgements), the credit line at the end of an article, and
    /// the privacy note.
    static var prelaunchSteps: [UITour.Step] {
        [
            .init(name: "50-acknowledgements", settle: 1.0) { app in
                closeSettings(app)
                app.downloads.groups = []
                app.openAcknowledgements()
            },
            .init(name: "51-library-attribution", settle: 1.0) { app in
                closeSettings(app)
                app.chat.readerVisible = false
                app.chat.libraryOpen = true
                let ref =
                    app.browser.featured?.ref
                    ?? app.library.reader.article(titled: "Earth", preferring: app.library.primaryArchiveID)
                if let ref { app.browser.openArticle(ref) }
                await waitUntil { app.browser.page.readyRef != nil }
                await scrollToEnd(app.browser.page.webView)
            },
            .init(name: "52-reader-attribution", settle: 1.0) { app in
                app.chat.libraryOpen = false
                select(app, title: bleachTitle)
                guard let c = app.chat.messages.last?.citations.first else { return }
                app.chat.openCitation(c)
                try? await Task.sleep(for: .seconds(1.8))
                if let window = UITour.mainWindow(),
                    let reader = webViews(in: window.contentView).first(where: { $0 !== app.browser.page.webView })
                {
                    await scrollToEnd(reader)
                }
            },
            .init(name: "53-onboarding-privacy", settle: 1.0) { app in
                app.chat.readerVisible = false
                app.prefs.prefs.onboardingComplete = false
                app.onboardingStep = 1
            },
        ]
    }

    private static func waitUntil(seconds: Double = 10, _ done: () -> Bool) async {
        let started = Date()
        while !done(), Date().timeIntervalSince(started) < seconds {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private static func scrollToEnd(_ webView: WKWebView) async {
        _ = await webView.evaluateString(
            "window.scrollTo(0, document.documentElement.scrollHeight); String(window.scrollY)", timeout: .seconds(1))
    }

    private static func webViews(in view: NSView?) -> [WKWebView] {
        guard let view else { return [] }
        if let web = view as? WKWebView, !web.isHiddenOrHasHiddenAncestor { return [web] }
        return view.subviews.flatMap { webViews(in: $0) }
    }

    static func reset(_ app: AppState) async {
        closeSettings(app)
        SystemMemory.simulatedFreeDiskBytes = nil
        app.customizingLibrary = false
        app.settings.select(.models)
        app.updater.simulate(nil)
        resizeMainWindow(UITour.windowSize)
        SystemMemory.simulatedGB = nil
        expandOtherModels = false
        app.setExpanded([])
        app.downloads.groups = []
        app.chat.readerVisible = false
        app.chat.showThreadSearch = false
        app.chat.generationError = nil
        app.chat.isGenerating = false
        app.chat.statusLine = nil
        try? await Task.sleep(for: .seconds(0.4))
    }

    /// Past onboarding with a model ready, as 03-chat-empty leaves things, so a step run alone
    /// with --only doesn't land on onboarding.
    static func chatReady(_ app: AppState) {
        app.prefs.prefs.onboardingComplete = true
        if app.activeModel == nil {
            app.prefs.prefs.activeModelID = app.catalog.models.first { app.installedDirectory(for: $0) != nil }?.id
        }
        app.chat.modelStatus = .ready(name: "Qwen3.5 9B")
    }

    /// Onboarding's Library step as a 16 GB Mac with this much free space sees it (the steps'
    /// notes assume the 16 GB model), with a measured speed of 100 Mbit/s so the time estimate
    /// always reads the same.
    static func onboardingLibrary(_ app: AppState, freeGB: Int64) {
        closeSettings(app)
        app.downloads.groups = []
        SystemMemory.simulatedGB = 16
        SystemMemory.simulatedFreeDiskBytes = freeGB * RecommendedLibrary.gigabyte
        app.prefs.prefs.downloadSpeed = tourSpeed
        app.customizingLibrary = false
        app.setExpanded([])
        app.prefs.prefs.onboardingComplete = false
        app.onboardingStep = 2
    }

    /// 100 Mbit/s, measured over an hour.
    static let tourSpeed = MeasuredSpeed(bytesPerSecond: 12_500_000, seconds: 3600)

    // MARK: Map

    /// Centres the map once its page is up, with no search or place card in the way.
    static func showMap(_ app: AppState, lon: Double, lat: Double, zoom: Double) async {
        app.chat.readerVisible = false
        app.chat.libraryOpen = true
        app.browser.open(.map)
        let map = app.maps.controller
        map.clearSearch()
        map.clearSelection()
        map.show(lon: lon, lat: lat, zoom: zoom)
        let started = Date()
        while !map.ready, Date().timeIntervalSince(started) < 10 {
            try? await Task.sleep(for: .milliseconds(200))
        }
        map.show(lon: lon, lat: lat, zoom: zoom)
        UITour.log("map packs: \(app.maps.drawOrder.map { "\($0.id) z\($0.minZoom)-\($0.maxZoom)" }.joined(separator: ", "))")
    }

    // MARK: Windows

    static func closeSettings(_ app: AppState) {
        DS.Motion.snap { app.settings.close() }
    }

    /// Keeps the window centred, so the small-window step looks like a real small window.
    static func resizeMainWindow(_ size: NSSize) {
        guard let window = UITour.mainWindow() else { return }
        window.setContentSize(size)
        window.center()
    }

    // MARK: Demo data

    /// Onboarding opens with "Other models" shown (the too-big model step).
    static var expandOtherModels = false

    static let bleachTitle = "Making water safe with bleach"
    static let errorTitle = "Treating a minor burn"

    private static var seeded = false

    static func seed(_ app: AppState) {
        guard !seeded else { return }
        seeded = true
        let db = app.chat.db
        let day: TimeInterval = 86_400
        let now = Date()
        let threads: [(String, TimeInterval)] = [
            ("Saving tomato seeds for next year", 47 * day),
            ("How vaccines train the immune system", 21 * day),
            ("Fixing a leaking kitchen tap", 12 * day),
            ("Why the sky is blue", 4 * day),
            ("Signs of dehydration in children", 3 * day),
            ("Roman roads and how they were built", 1 * day),
            (errorTitle, 3600),
            (bleachTitle, 60),
        ]
        let citations = realCitations(app) ?? demoCitations
        for (title, age) in threads {
            guard let t = try? db.createThread(title: title) else { continue }
            let date = now.addingTimeInterval(-age)
            if title == bleachTitle {
                for m in demoConversation(threadID: t.id, citations: citations) { try? db.upsertMessage(m) }
            } else {
                let question =
                    title == errorTitle ? "What should I do right after burning my hand on the stove?" : title
                try? db.upsertMessage(
                    ChatMessage(
                        id: UUID().uuidString, threadID: t.id, role: .user, content: question, createdAt: date,
                        thinking: nil, thinkingDuration: nil, citations: [], isStreaming: false))
                if title != errorTitle {
                    try? db.upsertMessage(
                        ChatMessage(
                            id: UUID().uuidString, threadID: t.id, role: .assistant,
                            content: "Here's a short overview.", createdAt: date, thinking: nil,
                            thinkingDuration: nil, citations: [], isStreaming: false))
                }
            }
            try? db.setThreadUpdatedAt(id: t.id, date: date)
        }
        try? db.setMemoryFacts([
            MemoryFact(id: "m1", text: "I live in Toronto.", createdAt: now),
            MemoryFact(id: "m2", text: "Prefer metric units.", createdAt: now),
            MemoryFact(id: "m3", text: "I'm vegetarian.", createdAt: now),
        ])
        app.chat.reloadThreads()
    }

    static func select(_ app: AppState, title: String) {
        guard let t = app.chat.threads.first(where: { $0.title == title }) else { return }
        app.chat.selectedThreadID = nil
        app.chat.selectThread(t.id)
    }

    static func realCitations(_ app: AppState) -> [Citation]? {
        let queries = ["water", "chlorine", "drinking"]
        var out: [Citation] = []
        for q in queries {
            let hits = app.library.searchAttributed(q, limit: 5)
            guard let hit = hits.first,
                !out.contains(where: { $0.path == hit.path })
            else { continue }
            out.append(
                Citation(
                    id: UUID().uuidString, index: out.count + 1, title: hit.title, path: hit.path,
                    archiveID: hit.archiveID, snippet: "Water is an inorganic compound"))
        }
        return out.isEmpty ? nil : out
    }

    static func fakeDownloads(_ app: AppState, failed: Bool) {
        let model = app.catalog.models.first { $0.id == "qwen3.6-35b-a3b" } ?? app.catalog.models[0]
        var modelGroup = DownloadGroup(id: model.id, label: model.name, totalBytes: model.bytes)
        modelGroup.completedBytes = Int64(Double(model.bytes) * 0.42)
        if failed {
            modelGroup.state = .failed
            modelGroup.error = "You're offline. It resumes when you retry."
            app.downloads.groups = [modelGroup]
            app.chat.modelStatus = .failed(name: model.name, message: "The download didn't finish.")
        } else {
            var wiki = DownloadGroup(id: "wikimed", label: "WikiMed", totalBytes: 2_100_000_000)
            wiki.completedBytes = 1_400_000_000
            app.downloads.groups = [modelGroup, wiki]
            app.downloadActivity.timeLeft = DownloadETA.text(forSeconds: DownloadETA.rounded(12 * 60))
            app.chat.modelStatus = .downloading(name: model.name, fraction: 0.42)
        }
    }

    /// Full English Wikipedia (text only), paused part way.
    static func pausedWikipedia(_ app: AppState) -> DownloadGroup {
        let wiki = app.catalog.library.first { $0.id == "wikipedia" }
        let variant = wiki?.chooseOne?["text"]
        let id = variant.map { "wikipedia:\($0.kiwixName)_\($0.flavour)" } ?? "wikipedia"
        let label = variant?.label.map { "Wikipedia (\($0))" } ?? "Wikipedia"
        var group = DownloadGroup(id: id, label: label, totalBytes: variant?.bytes ?? 52_690_707_456)
        group.completedBytes = 12_300_000_000
        group.state = .paused
        return group
    }

    // MARK: Real end-to-end

    static func runE2E(_ app: AppState, question: String) async {
        app.prefs.prefs.onboardingComplete = true
        if let model = app.catalog.models.first(where: { app.installedDirectory(for: $0) != nil }) {
            app.prefs.prefs.activeModelID = model.id
        }
        await app.warmEngine()
        UITour.log("e2e: model status \(app.chat.modelStatus)")
        app.chat.newChat()
        app.chat.send(question)
        let started = Date()
        var capturedStatus = false
        while app.chat.isGenerating || Date().timeIntervalSince(started) < 1 {
            try? await Task.sleep(for: .milliseconds(250))
            if Date().timeIntervalSince(started) > 420 { break }
            if !capturedStatus, let status = app.chat.statusLine, status.hasPrefix("Search"),
                let dir = UITour.outputDirectory, let window = UITour.mainWindow()
            {
                capturedStatus = true
                try? await Task.sleep(for: .milliseconds(400))
                let appearance = NSApp.appearance?.name == .darkAqua ? "dark" : "light"
                _ = WindowSnapshot.capture(window, to: dir.appendingPathComponent("20-e2e-status-\(appearance).png"))
                UITour.log("e2e status: \(status)")
            }
        }
        let last = app.chat.messages.last
        UITour.log(
            "e2e: \(Int(Date().timeIntervalSince(started)))s, \(last?.citations.count ?? 0) citations, error=\(app.chat.generationError ?? "none")"
        )
        UITour.log("e2e citations: \(last?.citations.map { "[\($0.index)] \($0.title)" }.joined(separator: ", ") ?? "")")
        UITour.log("e2e answer: \(last?.content.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "")")
        let placeholder = ChatController.title(from: question)
        let titled = Date()
        func title() -> String { app.chat.threads.first { $0.id == app.chat.selectedThreadID }?.title ?? "" }
        while title() == placeholder, Date().timeIntervalSince(titled) < 20 {
            try? await Task.sleep(for: .milliseconds(250))
        }
        UITour.log("e2e title after \(Int(Date().timeIntervalSince(titled)))s: \(title())")
        UITour.log("e2e memory note: \(last?.memoryNote ?? "none"); facts: \(((try? app.chat.db.memoryFacts()) ?? []).map(\.text))")
    }

    static func demoConversation(threadID: String, citations: [Citation]) -> [ChatMessage] {
        [
            ChatMessage(
                id: "tour-u1", threadID: threadID, role: .user,
                content: "How much bleach do I need to make water safe to drink?",
                createdAt: Date().addingTimeInterval(-60), thinking: nil, thinkingDuration: nil, citations: [],
                isStreaming: false),
            ChatMessage(
                id: "tour-a1", threadID: threadID, role: .assistant,
                content: demoAnswer,
                createdAt: Date().addingTimeInterval(-55), thinking: nil, thinkingDuration: nil,
                citations: citations, isStreaming: false),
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
