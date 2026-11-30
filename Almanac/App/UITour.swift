import AppKit
import SwiftUI

/// `--ui-tour <dir>` walks the real app window through every screen, in light and dark,
/// and writes window snapshots to `<dir>`. Pair with `ALMANAC_DATA_ROOT` so it runs on
/// throwaway data. Used for design review (see Scripts/ui-tour.sh).
@MainActor
enum UITour {
    struct Step {
        var name: String
        var settle: Double = 0.7
        var window: WindowKind = .main
        var prepare: (AppState) async -> Void
    }

    enum WindowKind { case main, settings, acknowledgements }

    static var outputDirectory: URL? { path(after: "--ui-tour") }

    /// True when a screenshot or motion tour drives the app (no engine warm-up, throwaway data).
    static var isActive: Bool {
        outputDirectory != nil || MotionTour.directory != nil || AgentEval.directory != nil
            || AgentEval.pairsFile != nil || AgentEval.resultsFile != nil || LibraryBench.directory != nil
    }

    static func path(after flag: String) -> URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), args.indices.contains(i + 1) else { return nil }
        return URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath, isDirectory: true)
    }

    static var only: Set<String> {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--only"), args.indices.contains(i + 1) else { return [] }
        return Set(args[i + 1].split(separator: ",").map(String.init))
    }

    static var appearances: [String] {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--appearance"), args.indices.contains(i + 1) else {
            return ["light", "dark"]
        }
        return [args[i + 1]]
    }

    /// `--e2e "<question>"` adds a real model run to the tour.
    static var e2eQuestion: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--e2e"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    static var openSettings: (() -> Void)?
    /// Opens a window scene by id (Acknowledgements).
    static var openWindow: ((String) -> Void)?

    private static var started = false

    static func startIfRequested(app: AppState) {
        if !started, AgentEval.pairsFile != nil || AgentEval.resultsFile != nil {
            started = true
            if let pairs = AgentEval.pairsFile { AgentEval.scorePairs(pairs) }
            if let results = AgentEval.resultsFile { AgentEval.resolveResults(results) }
            NSApp.terminate(nil)
            return
        }
        if let dir = AgentEval.directory, !started {
            started = true
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            Task { @MainActor in await AgentEval.run(app: app, dir: dir) }
            return
        }
        if let dir = LibraryBench.directory, !started {
            started = true
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.0))
                await LibraryBench.run(app: app, dir: dir)
            }
            return
        }
        guard let dir = outputDirectory ?? MotionTour.directory, !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.0))
            if outputDirectory != nil {
                await run(app: app, dir: dir)
            } else {
                await MotionTour.run(app: app, dir: dir)
            }
        }
    }

    private static func run(app: AppState, dir: URL) async {
        NSApp.activate(ignoringOtherApps: true)
        if let window = mainWindow() {
            window.setContentSize(NSSize(width: 1280, height: 820))
            window.center()
        }
        let selected = only
        for appearance in appearances {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            for step in TourScript.steps where selected.isEmpty || selected.contains(step.name) {
                await step.prepare(app)
                try? await Task.sleep(for: .seconds(step.settle))
                let target =
                    switch step.window {
                    case .main: mainWindow()
                    case .settings: settingsWindow()
                    case .acknowledgements: acknowledgementsWindow()
                    }
                guard let target else {
                    log("\(step.name)-\(appearance): window not found")
                    continue
                }
                let url = dir.appendingPathComponent("\(step.name)-\(appearance).png")
                let ok = WindowSnapshot.capture(target, to: url)
                log("\(url.lastPathComponent): \(ok ? "ok" : "FAILED")")
            }
            await TourScript.reset(app)
        }
        log("done")
        try? await Task.sleep(for: .seconds(0.3))
        NSApp.terminate(nil)
    }

    static func mainWindow() -> NSWindow? {
        NSApp.windows.first {
            $0.isVisible && $0.sheetParent == nil && !isSettings($0) && !isAcknowledgements($0) && $0.frame.width > 500
        }
    }

    static func acknowledgementsWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && isAcknowledgements($0) }
    }

    private static func isAcknowledgements(_ w: NSWindow) -> Bool {
        (w.identifier?.rawValue ?? "").hasPrefix(AboutAlmanac.windowID)
    }

    static func settingsWindow() -> NSWindow? {
        if let sheet = mainWindow()?.attachedSheet { return sheet }
        return NSApp.windows.first { $0.isVisible && isSettings($0) }
    }

    private static func isSettings(_ w: NSWindow) -> Bool {
        (w.identifier?.rawValue ?? "").localizedCaseInsensitiveContains("settings")
    }

    static func log(_ line: String) {
        fputs("[ui-tour] \(line)\n", stderr)
        guard let dir = outputDirectory ?? MotionTour.directory ?? AgentEval.directory ?? LibraryBench.directory else {
            return
        }
        let url = dir.appendingPathComponent("tour.log")
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
