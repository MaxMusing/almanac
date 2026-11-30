import Foundation
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case models, library, memory
    var id: String { rawValue }
    var title: String {
        switch self {
        case .models: "Models"
        case .library: "Library"
        case .memory: "Memory"
        }
    }
    var icon: Icon.Name {
        switch self {
        case .models: .cpu
        case .library: .library
        case .memory: .brain
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    let prefs = PreferencesStore.shared
    let downloads = DownloadManager.shared
    let library = LibraryService.shared
    let maps = MapLibrary.shared
    let browser = LibraryBrowser()
    let catalog: Catalog

    @Published var unsupportedDevice = false
    @Published var onboardingStep = 1
    @Published var settingsPane: SettingsPane = .models

    private let mlx = MLXEngine()
    private let mock = MockEngine()
    let chat: ChatController
    private var retryActions: [String: () -> Void] = [:]

    init() {
        catalog = CatalogStore.bundled()
        chat = ChatController(engine: mock)
        bootstrap()
    }

    func bootstrap() {
        if !SystemMemory.isAppleSilicon || SystemMemory.totalGB < catalog.minMemoryGB {
            unsupportedDevice = true
        }
        library.refreshFromDisk()
        maps.configure(catalog: catalog)
        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !UITour.isActive && !isTestHost {
            Task { await warmEngine() }
        }
    }

    var activeModel: CatalogModel? {
        prefs.prefs.activeModelID.flatMap { id in catalog.models.first { $0.id == id } }
    }

    /// Folder of a downloaded, verified model.
    func installedDirectory(for model: CatalogModel) -> URL? {
        let dirs =
            (try? FileManager.default.contentsOfDirectory(
                at: AppPaths.models, includingPropertiesForKeys: nil)) ?? []
        return dirs.first {
            $0.lastPathComponent.hasPrefix(model.id + "@")
                && FileManager.default.fileExists(atPath: $0.appendingPathComponent(".ready").path)
        }
    }

    func warmEngine() async {
        guard let model = activeModel else {
            chat.setEngine(mock)
            chat.modelStatus = .none
            return
        }
        guard let dir = installedDirectory(for: model) else {
            chat.setEngine(mock)
            chat.modelStatus = .downloading(name: model.name, fraction: downloads.group(model.id)?.fraction)
            return
        }
        chat.modelStatus = .loading(name: model.name)
        do {
            try await mlx.load(modelDirectory: dir, modelID: model.id)
            // Measuring what reasoning costs (Scripts/agent-eval.sh … --eval-thinking).
            if AgentEval.directory != nil, CommandLine.arguments.contains("--eval-thinking") { mlx.enableThinking = true }
            chat.setEngine(mlx)
            chat.modelStatus = .ready(name: model.name)
        } catch {
            print("MLX load failed: \(error)")
            chat.setEngine(mock)
            chat.modelStatus = .failed(name: model.name, message: error.localizedDescription)
        }
    }

    // MARK: Downloads

    func getModel(_ model: CatalogModel, activate: Bool = true) {
        if activate { prefs.prefs.activeModelID = model.id }
        retryActions[model.id] = { [weak self] in self?.getModel(model, activate: activate) }
        if activate, installedDirectory(for: model) == nil {
            chat.modelStatus = .downloading(name: model.name, fraction: 0)
        }
        Task {
            do {
                let url = try await downloads.downloadHuggingFaceModel(model)
                if prefs.prefs.activeModelID == model.id {
                    prefs.prefs.activeModelPath = url.path
                    await warmEngine()
                }
            } catch {
                print("model download error \(error)")
            }
        }
    }

    func useModel(_ model: CatalogModel) {
        prefs.prefs.activeModelID = model.id
        prefs.prefs.activeModelPath = installedDirectory(for: model)?.path
        Task { await warmEngine() }
    }

    func removeModel(_ model: CatalogModel) {
        guard prefs.prefs.activeModelID != model.id, let dir = installedDirectory(for: model) else { return }
        try? FileManager.default.removeItem(at: dir)
        objectWillChange.send()
    }

    func getLibraryItem(_ item: CatalogLibraryItem, variant: CatalogZimVariant? = nil) {
        if item.source == "pmtiles" {
            retryActions[item.id] = { [weak self] in self?.getLibraryItem(item) }
            Task { try? await maps.install(item, downloads: downloads) }
            return
        }
        let name = variant?.kiwixName ?? item.kiwixName
        guard let name else { return }
        let flavour = variant?.flavour ?? item.flavour ?? ""
        let label = variant?.label.map { "\(item.name) (\($0))" } ?? item.name
        let bytes = variant?.bytes ?? item.bytes ?? 0
        let groupID = variant.map { "\(item.id):\($0.kiwixName)_\($0.flavour)" } ?? item.id
        retryActions[groupID] = { [weak self] in self?.getLibraryItem(item, variant: variant) }
        Task {
            do {
                let url = try await downloads.downloadKiwix(
                    name: name, flavour: flavour, label: label, bytes: bytes, itemID: groupID)
                try library.open(url: url)
            } catch {
                print("library download error \(error)")
            }
        }
    }

    func retryDownload(_ id: String) {
        downloads.groups.removeAll { $0.id == id }
        retryActions[id]?()
    }

    func retryFailedDownloads() {
        let failed = downloads.groups.filter { $0.state == .failed }.map(\.id)
        downloads.dismissFailed()
        for id in failed { retryActions[id]?() }
    }

    func completeOnboarding(model: CatalogModel, wikipedia: CatalogZimVariant?, extras: [CatalogLibraryItem]) {
        prefs.prefs.activeModelID = model.id
        prefs.prefs.onboardingComplete = true
        if installedDirectory(for: model) == nil {
            getModel(model)
        } else {
            Task { await warmEngine() }
        }
        if let wiki = catalog.library.first(where: { $0.id == "wikipedia" }), let wikipedia {
            prefs.prefs.useTestWikipedia = wikipedia.kiwixName == wiki.testVariant?.kiwixName
            getLibraryItem(wiki, variant: wikipedia)
        }
        for extra in extras { getLibraryItem(extra) }
    }
}
