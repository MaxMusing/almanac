import AppKit
import SwiftUI

/// `--motion-tour <dir>` plays scripted interactions on the real window and records each one
/// to `<dir>/<scene>.mov`, logging main-thread frame pacing per scene. Clicks and keys are
/// posted as in-process events, so the real cursor and other apps are never touched.
/// Combine with `--slow-motion 4` (Debug) to review animations frame by frame.
@MainActor
enum MotionTour {
    struct Scene {
        var name: String
        var prepare: (AppState) async -> Void = { _ in }
        var play: (AppState) async -> Void
    }

    static var directory: URL? { UITour.path(after: "--motion-tour") }

    static func run(app: AppState, dir: URL) async {
        NSApp.activate(ignoringOtherApps: true)
        if let window = UITour.mainWindow() {
            window.setContentSize(NSSize(width: 1280, height: 820))
            window.center()
        }
        NSApp.appearance = NSAppearance(named: UITour.appearances.first == "dark" ? .darkAqua : .aqua)
        let selected = UITour.only
        for scene in scenes where selected.isEmpty || selected.contains(scene.name) {
            await scene.prepare(app)
            try? await Task.sleep(for: .seconds(0.8))
            guard let window = UITour.mainWindow(), let view = window.contentView else { continue }
            // TOUR_NO_VIDEO=1 measures frame pacing without the capture's own WindowServer load.
            let recorder =
                ProcessInfo.processInfo.environment["TOUR_NO_VIDEO"] == "1"
                ? nil
                : WindowRecorder(
                    windowNumber: window.windowNumber, url: dir.appendingPathComponent("\(scene.name).mov"))
            let monitor = FrameMonitor()
            recorder?.start()
            monitor.start(in: view)
            await scene.play(app)
            let summary = monitor.stop()
            let frames = await recorder?.stop() ?? 0
            UITour.log("\(scene.name): \(summary); video \(frames) frames")
            await TourScript.reset(app)
        }
        UITour.log("done")
        try? await Task.sleep(for: .seconds(0.3))
        NSApp.terminate(nil)
    }

    static var scenes: [Scene] {
        var scenes: [Scene] = [
            Scene(name: "m1-palette", prepare: chatReady) { _ in
                await wait(0.5)
                await key("k", code: 40, modifiers: .command)
                await wait(0.8)
                await type("ro")
                await wait(0.5)
                for code in [125, 125, 126] as [UInt16] {
                    await key(arrow(code), code: code)
                    await wait(0.35)
                }
                await key("\u{1b}", code: 53)
                await wait(0.8)
            },
            Scene(
                name: "m2-send",
                prepare: { app in
                    await chatReady(app)
                    app.chat.newChat()
                },
                play: { app in
                    await wait(0.5)
                    await type("Why is the sky blue?")
                    await key("\r", code: 36)
                    await waitForAnswer(app)
                    await wait(1.0)
                    await type("Roman roads")
                    await wait(0.3)
                    await click("composer-send", hold: 0.12)
                    await waitForAnswer(app)
                    await wait(1.2)
                }
            ),
            Scene(name: "m3-reader", prepare: chatReady) { _ in
                await wait(0.5)
                await click("citation-1")
                await wait(1.6)
                await click("reader-close")
                await wait(1.0)
                await key("r", code: 15, modifiers: [.command, .option])
                await wait(1.2)
                await key("r", code: 15, modifiers: [.command, .option])
                await wait(0.8)
            },
            Scene(name: "m4-threads", prepare: chatReady) { _ in
                await wait(0.5)
                for title in ["Why the sky is blue", "Roman roads and how they were built", TourScript.bleachTitle] {
                    await click("thread-\(title)")
                    await wait(0.7)
                }
                await key("n", code: 45, modifiers: .command)
                await wait(0.7)
                await click("thread-\(TourScript.bleachTitle)")
                await wait(0.7)
            },
            Scene(
                name: "m5-onboarding",
                prepare: { app in
                    app.prefs.prefs.onboardingComplete = false
                    app.onboardingStep = 1
                },
                play: { app in
                    await wait(0.6)
                    await click("onboarding-more")
                    await wait(0.9)
                    await click("onboarding-more")
                    await wait(0.9)
                    await click("onboarding-continue", hold: 0.35)
                    await wait(1.0)
                    await click("onboarding-back")
                    await wait(1.0)
                    await key("\r", code: 36)
                    await wait(0.8)
                    app.onboardingStep = 1
                    app.prefs.prefs.onboardingComplete = true
                }
            ),
            Scene(name: "m7-search-and-edit", prepare: chatReady) { app in
                await wait(0.5)
                await click("sidebar-search")
                await wait(0.6)
                await type("ro")
                await wait(0.5)
                snapshot("m7-search-typed")
                await key("\u{1b}", code: 53)
                await wait(0.6)
                // The pencil only appears on hover, which posted events can't produce.
                DS.Motion.snap { app.chat.editingMessageID = "tour-u1" }
                await wait(0.6)
                await type(" for 10 litres")
                await wait(0.4)
                snapshot("m7-editing")
                await key("\u{1b}", code: 53)
                await wait(0.6)
                await key("\u{1b}", code: 53)
                await wait(0.6)
                UITour.log("m7: editing \(app.chat.editingMessageID ?? "none"), question \(app.chat.messages.first?.content ?? "")")
            },
            // The model starts loading in the same update that swaps the conversation for a new chat,
            // the layout pass that used to send the spinner looping in from the window's corner.
            // Frames a-c should show it in one place, only turned.
            Scene(name: "m8-model-loading", prepare: chatReady) { app in
                await wait(0.5)
                app.chat.newChat()
                app.chat.modelStatus = .loading(name: "Qwen3.6 35B-A3B")
                for frame in ["a", "b", "c"] {
                    await wait(0.4)
                    snapshot("m8-loading-\(frame)")
                }
                TourScript.select(app, title: TourScript.bleachTitle)
                await wait(1.2)
                app.chat.modelStatus = .ready(name: "Qwen3.5 9B")
                await wait(0.6)
            },
            // The first article opened after launch (cold web view), then a second one from home:
            // each should appear in place with one short fade, nothing sliding or reflowing.
            Scene(name: "m9-library-open", prepare: chatReady) { app in
                app.chat.readerVisible = false
                app.browser.resetForTour()
                app.chat.show(.library)
                app.browser.loadFeatured()
                await wait(1.2)
                for (pass, title) in ["Earth", "Moon"].enumerated() {
                    let ref =
                        (pass == 0 ? app.browser.featured?.ref : nil)
                        ?? app.library.reader.article(titled: title, preferring: app.library.primaryArchiveID)
                    guard let ref else {
                        UITour.log("m9: no article \(title)")
                        continue
                    }
                    app.browser.openArticle(ref)
                    let started = Date()
                    while app.browser.page.readyRef == nil, Date().timeIntervalSince(started) < 10 { await wait(0.02) }
                    for frame in ["a", "b", "c"] {
                        snapshot("m9-open\(pass + 1)-\(frame)")
                        await wait(0.12)
                    }
                    UITour.log("m9: \(ref.path) shown in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                    await wait(1.2)
                    app.browser.open(.home)
                    await wait(0.8)
                }
                app.chat.show(.chat)
            },
            // Map search with the keyboard: ⌘F, a category word, the arrows through the results,
            // Return to fly there, then a category shortcut's list and pins. The panel should
            // grow and shrink in place, never jump, and the camera glide or fly, never cut.
            Scene(
                name: "m10-map-search",
                prepare: { app in
                    await chatReady(app)
                    await TourScript.showMap(app, lon: -79.3832, lat: 43.6532, zoom: 13)
                },
                play: { app in
                    await wait(1.0)
                    await key("f", code: 3, modifiers: .command)
                    await wait(0.8)
                    snapshot("m10-suggestions")
                    await type("pharm")
                    await wait(0.8)
                    for code in [125, 125, 126] as [UInt16] {
                        await key(arrow(code), code: code)
                        await wait(0.35)
                    }
                    await key("\r", code: 36)
                    await wait(2.2)
                    snapshot("m10-place")
                    if let category = app.maps.controller.shortcuts.first {
                        app.maps.controller.showNearby(category)
                    }
                    await wait(2.0)
                    snapshot("m10-category")
                    await key("\u{1b}", code: 53)
                    await wait(0.8)
                    app.maps.controller.clearSelection()
                    app.chat.show(.chat)
                }
            ),
        ]
        if let question = UITour.e2eQuestion {
            scenes.append(
                Scene(
                    name: "m6-stream",
                    prepare: { app in
                        await chatReady(app)
                        if app.activeModel == nil,
                            let installed = app.catalog.models.first(where: { app.installedDirectory(for: $0) != nil })
                        {
                            app.prefs.prefs.activeModelID = installed.id
                        }
                        await app.warmEngine()
                        UITour.log("m6-stream: model status \(app.chat.modelStatus)")
                        app.chat.newChat()
                    }
                ) { app in
                    await wait(0.4)
                    await type(question)
                    await key("\r", code: 36)
                    let started = Date()
                    while app.chat.isGenerating, app.chat.live.message?.content.isEmpty ?? true,
                        Date().timeIntervalSince(started) < 120
                    {
                        await wait(0.05)
                    }
                    UITour.log(String(format: "m6-stream: first words after %.1fs", Date().timeIntervalSince(started)))
                    await waitForAnswer(app, timeout: 240)
                    UITour.log("m6-stream: answered in \(Int(Date().timeIntervalSince(started)))s")
                    await wait(1.0)
                })
        }
        return scenes
    }

    // MARK: Setup

    static func chatReady(_ app: AppState) async {
        app.prefs.prefs.onboardingComplete = true
        app.chat.modelStatus = .ready(name: "Qwen3.5 9B")
        TourScript.seed(app)
        TourScript.select(app, title: TourScript.bleachTitle)
    }

    static func waitForAnswer(_ app: AppState, timeout: Double = 30) async {
        let started = Date()
        await wait(0.2)
        while app.chat.isGenerating, Date().timeIntervalSince(started) < timeout {
            await wait(0.1)
        }
    }

    // MARK: Events

    static func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Writes `<dir>/<name>-<appearance>.png` mid-scene.
    static func snapshot(_ name: String) {
        guard let dir = directory, let window = UITour.mainWindow() else { return }
        let url = dir.appendingPathComponent("\(name)-\(UITour.appearances.first ?? "light").png")
        UITour.log("\(url.lastPathComponent): \(WindowSnapshot.capture(window, to: url) ? "ok" : "FAILED")")
    }

    static func arrow(_ code: UInt16) -> String {
        let scalar = code == 125 ? NSDownArrowFunctionKey : NSUpArrowFunctionKey
        return String(Character(UnicodeScalar(UInt16(scalar))!))
    }

    static func key(_ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) async {
        guard let window = NSApp.keyWindow ?? UITour.mainWindow() else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
            {
                NSApp.postEvent(event, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    static func type(_ text: String) async {
        for ch in text {
            await key(String(ch), code: ch == " " ? 49 : 0)
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// Clicks the centre of a view tagged with `.tourAnchor(name)`, hovering it first so
    /// controls that only appear on hover are there to click.
    static func click(_ name: String, hold: Double = 0.07) async {
        guard let window = UITour.mainWindow(), let content = window.contentView,
            let frame = TourAnchors.frames[name]
        else {
            UITour.log("anchor \(name) not found")
            return
        }
        let point = NSPoint(x: frame.midX, y: content.bounds.height - frame.midY)
        mouse(.mouseMoved, at: point, in: window)
        try? await Task.sleep(for: .seconds(0.3))
        mouse(.leftMouseDown, at: point, in: window)
        try? await Task.sleep(for: .seconds(hold))
        mouse(.leftMouseUp, at: point, in: window)
    }

    private static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        if let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseDown ? 1 : 0)
        {
            NSApp.postEvent(event, atStart: false)
        }
    }
}

/// Window-space frames of the few controls the motion tour clicks.
@MainActor
enum TourAnchors {
    static let enabled = MotionTour.directory != nil
    static var frames: [String: CGRect] = [:]
}

extension View {
    @ViewBuilder func tourAnchor(_ name: String) -> some View {
        if TourAnchors.enabled {
            onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: { frame in
                MainActor.assumeIsolated { TourAnchors.frames[name] = frame }
            }
        } else {
            self
        }
    }
}
