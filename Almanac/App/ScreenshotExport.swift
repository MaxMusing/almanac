import AppKit
import SwiftUI

enum ScreenshotExport {
    nonisolated(unsafe) static var isExporting = false

    @MainActor
    static func runIfRequested(appState: AppState) {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "--screenshots"),
            args.indices.contains(idx + 1)
        else { return }
        guard !isExporting else { return }
        isExporting = true

        let dir = URL(fileURLWithPath: (args[idx + 1] as NSString).expandingTildeInPath)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let logURL = dir.appendingPathComponent("export.log")
        try? Data().write(to: logURL)

        func log(_ s: String) {
            let line = s + "\n"
            fputs(line, stderr)
            if let data = line.data(using: .utf8),
                let handle = try? FileHandle(forWritingTo: logURL)
            {
                defer { try? handle.close() }
                try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        }

        log("Starting screenshot export → \(dir.path)")

        func wrap<V: View>(_ view: V) -> some View {
            view
                .environmentObject(appState)
                .environmentObject(appState.chat)
                .environmentObject(appState.prefs)
                .environmentObject(appState.downloads)
                .environmentObject(appState.library)
                .environment(\.almanacScreenshotting, true)
        }

        capture(
            wrap(OnboardingView(initialStep: 1)), size: CGSize(width: 1100, height: 720),
            to: dir.appendingPathComponent("01-onboarding-model.png"), log: log)
        capture(
            wrap(OnboardingView(initialStep: 2)), size: CGSize(width: 1100, height: 720),
            to: dir.appendingPathComponent("02-onboarding-library.png"), log: log)

        seedDemoChat(appState.chat)
        appState.chat.readerVisible = false
        // ImageRenderer needs a tick for @Published updates
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        capture(
            wrap(MainChatView()), size: CGSize(width: 1280, height: 800),
            to: dir.appendingPathComponent("03-main-chat.png"), log: log)

        appState.chat.readerVisible = true
        appState.chat.readerCitation = Citation(
            id: "demo", index: 1, title: "Water chlorination",
            path: "A/Water_chlorination", archiveID: "demo",
            snippet: "Chlorine is used to disinfect water…")
        capture(
            wrap(MainChatView()), size: CGSize(width: 1280, height: 800),
            to: dir.appendingPathComponent("04-reader-panel.png"), log: log)

        capture(
            wrap(
                SettingsView()
                    .padding()
                    .frame(width: 580, height: 540, alignment: .topLeading)
                    .background(AlmanacBackground())
            ),
            size: CGSize(width: 580, height: 540),
            to: dir.appendingPathComponent("05-settings.png"), log: log)

        log("Screenshots written to \(dir.path)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            exit(0)
        }
    }

    @MainActor
    private static func seedDemoChat(_ chat: ChatController) {
        if chat.selectedThreadID == nil {
            chat.reloadThreads()
        }
        let tid = chat.selectedThreadID ?? "demo"
        chat.messages = [
            ChatMessage(
                id: "u1", threadID: tid, role: .user,
                content: "How much bleach per litre to disinfect water?",
                createdAt: Date(), thinking: nil, thinkingDuration: nil, citations: [],
                isStreaming: false),
            ChatMessage(
                id: "a1", threadID: tid, role: .assistant,
                content:
                    "For clear water with ~5–6% household bleach, use **2 drops per litre**, mix, and wait **30 minutes** before drinking. Filter cloudy water first and double the dose.",
                createdAt: Date(), thinking: "Checking Library sources.", thinkingDuration: 4,
                citations: [
                    Citation(
                        id: "c1", index: 1, title: "Water chlorination",
                        path: "A/Water_chlorination", archiveID: "demo", snippet: nil),
                    Citation(
                        id: "c2", index: 2, title: "Portable water purification",
                        path: "A/Portable_water_purification", archiveID: "demo", snippet: nil),
                ], isStreaming: false),
        ]
    }

    @MainActor
    private static func capture<V: View>(
        _ view: V, size: CGSize, to url: URL, log: (String) -> Void
    ) {
        let root = view
            .frame(width: size.width, height: size.height)
            .preferredColorScheme(.light)
        let renderer = ImageRenderer(content: root)
        renderer.scale = 2
        // Force layout
        renderer.proposedSize = .init(width: size.width, height: size.height)
        guard let image = renderer.nsImage,
            let tiff = image.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:])
        else {
            log("Failed to render \(url.lastPathComponent)")
            return
        }
        do {
            try png.write(to: url)
            log("Wrote \(url.lastPathComponent) (\(png.count) bytes)")
        } catch {
            log("Write failed \(url.lastPathComponent): \(error)")
        }
    }
}
