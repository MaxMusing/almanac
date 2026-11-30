import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    let prefs = PreferencesStore.shared
    let downloads = DownloadManager.shared
    let library = LibraryService.shared
    let catalog: Catalog

    @Published var showSettings = false
    @Published var onboardingStep = 1
    @Published var unsupportedDevice = false
    @Published var engineReady = false
    @Published var bootMessage: String?

    private let mlx = MLXEngine()
    private let mock = MockEngine()
    let chat: ChatController

    init() {
        catalog = CatalogStore.bundled()
        // Start with mock; swap to MLX when model is on disk
        chat = ChatController(engine: mock)
        bootstrap()
    }

    func bootstrap() {
        if !SystemMemory.isAppleSilicon || SystemMemory.totalGB < catalog.minMemoryGB {
            unsupportedDevice = true
        }
        library.refreshFromDisk()
        Task { await warmEngine() }
    }

    func warmEngine() async {
        guard let modelID = prefs.prefs.activeModelID else {
            chat.setEngine(mock)
            engineReady = false
            return
        }
        let dir: URL
        if let path = prefs.prefs.activeModelPath {
            dir = URL(fileURLWithPath: path)
        } else {
            // Find matching folder
            let models = (try? FileManager.default.contentsOfDirectory(
                at: AppPaths.models, includingPropertiesForKeys: nil)) ?? []
            guard let match = models.first(where: { $0.lastPathComponent.hasPrefix(modelID) })
            else {
                chat.setEngine(mock)
                return
            }
            dir = match
        }
        let ready = dir.appendingPathComponent(".ready")
        guard FileManager.default.fileExists(atPath: ready.path) else {
            chat.setEngine(mock)
            return
        }
        bootMessage = "Loading \(modelID)…"
        do {
            try await mlx.load(modelDirectory: dir, modelID: modelID)
            chat.setEngine(mlx)
            engineReady = true
            bootMessage = nil
        } catch {
            print("MLX load failed, using mock: \(error)")
            chat.setEngine(mock)
            bootMessage = "Model load failed — using offline placeholder until restart."
            engineReady = false
        }
    }

    func completeOnboarding(model: CatalogModel, wikipediaChoice: String, extras: [CatalogLibraryItem], useTestWikipedia: Bool) {
        prefs.prefs.activeModelID = model.id
        prefs.prefs.wikipediaChoice = wikipediaChoice
        prefs.prefs.useTestWikipedia = useTestWikipedia
        prefs.prefs.onboardingComplete = true

        Task {
            // Start model download
            Task {
                do {
                    let url = try await downloads.downloadHuggingFaceModel(model)
                    prefs.prefs.activeModelPath = url.path
                    await warmEngine()
                } catch {
                    print("model download error \(error)")
                }
            }
            // Library downloads
            if let wiki = catalog.library.first(where: { $0.id == "wikipedia" }) {
                if useTestWikipedia, let test = wiki.testVariant {
                    Task {
                        do {
                            let url = try await downloads.downloadKiwix(
                                name: test.kiwixName, flavour: test.flavour,
                                label: test.label ?? "Wikipedia 100", bytes: test.bytes,
                                itemID: "wikipedia-test")
                            try library.open(url: url, id: "wikipedia-test")
                        } catch { print(error) }
                    }
                } else if let variant = wiki.chooseOne?[wikipediaChoice] {
                    Task {
                        do {
                            let url = try await downloads.downloadKiwix(
                                name: variant.kiwixName, flavour: variant.flavour,
                                label: variant.label ?? wiki.name, bytes: variant.bytes,
                                itemID: "wikipedia")
                            try library.open(url: url, id: "wikipedia")
                        } catch { print(error) }
                    }
                }
            }
            for extra in extras {
                guard let name = extra.kiwixName else { continue }
                Task {
                    do {
                        let url = try await downloads.downloadKiwix(
                            name: name, flavour: extra.flavour ?? "",
                            label: extra.name, bytes: extra.bytes ?? 0, itemID: extra.id)
                        try library.open(url: url, id: extra.id)
                    } catch { print(error) }
                }
            }
        }
    }
}
