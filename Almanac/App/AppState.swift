import Foundation
import SwiftUI
import os

/// Names of the "Show more" lists, for `AppState.expandedLists`.
enum ShowMoreList {
    static let onboardingLanguages = "onboarding-languages"
    static let onboardingMaps = "onboarding-maps"
    static let settingsLanguages = "settings-languages"
    static let settingsMaps = "settings-maps"
}

@MainActor
final class AppState: ObservableObject {
    private static let log = Logger(subsystem: "io.github.maxmusing.almanac", category: "model")
    /// Shown after "Couldn't load <model>." The technical error goes to the log.
    static let damagedModelMessage = "Its files may be damaged. You can pick another model in Settings."
    static let repairOfflineMessage = "It needs a few more files. Connect to the internet and try again."
    let prefs = PreferencesStore.shared
    let downloads = DownloadManager.shared
    /// Every download as one row per model or Library item, and the usual download speed.
    let downloadActivity: DownloadActivity
    let library = LibraryService.shared
    let maps = MapLibrary.shared
    let browser = LibraryBrowser()
    let updater = AppUpdater()
    let catalog: Catalog

    @Published var unsupportedDevice = false
    @Published var onboardingStep = 1
    /// Onboarding's step 2 shows the full Library pickers instead of the recommended Library.
    @Published var customizingLibrary = false
    /// The Settings dialog over the main window (⌘,).
    @Published var settings = SettingsDialog()
    /// The "Show more" lists that are open, by name; the UI tour opens them too.
    @Published private(set) var expandedLists: Set<String> = []
    /// Newer editions of Library files on this Mac (see `AppState+LibraryUpdates`).
    @Published var libraryUpdates: [LibraryUpdate] = []
    var libraryUpdateTask: Task<Void, Never>?
    /// Almanac drives plugged in (see `AppState+Drive`), and the drive sheet that's open.
    let drives = DriveWatcher()
    @Published var driveSheet: DriveSheet?

    private let mlx = MLXEngine()
    private let mock = MockEngine()
    let chat: ChatController
    var retryActions: [String: () -> Void] = [:]
    /// Onboarding's downloads, run one at a time (see `LibraryQueue`).
    private var libraryQueue = LibraryQueue()

    init() {
        let catalog = CatalogStore.bundled()
        self.catalog = catalog
        downloadActivity = DownloadActivity(downloads: .shared, preferences: .shared, catalog: catalog)
        chat = ChatController(engine: mock)
        bootstrap()
    }

    func bootstrap() {
        if !SystemMemory.isAppleSilicon || SystemMemory.totalGB < catalog.minMemoryGB {
            unsupportedDevice = true
        }
        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        // The UI tour links to the real Library, and tests run against real data: neither tidies files.
        if !UITour.isActive && !isTestHost { recoverLibraryUpdates() }
        library.refreshFromDisk()
        // A current edition that was opened just before Almanac quit, with the earlier one still here.
        for item in catalog.library where item.earlier != nil && isOpen(item.variants) {
            removeEarlierEditions(of: item)
        }
        maps.configure(catalog: catalog)
        restoreDownloads(resume: !UITour.isActive && !isTestHost)
        if !UITour.isActive && !isTestHost {
            removeOrphanedStaging()
            MyFiles.shared.resumeIndexing()
            Task { await warmEngine() }
            // After the restore, so the download that was going is waited for, not started twice.
            libraryQueue = LibraryQueue(entries: prefs.prefs.pendingLibrary ?? [])
            advanceLibraryQueue()
            startLibraryUpdates()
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
        // A model too big for this Mac crashes inside MLX, so it isn't loaded at all.
        let fit = ModelFit(model)
        guard fit.fits else {
            chat.setEngine(mock)
            chat.modelStatus = .failed(name: model.name, message: fit.loadMessage)
            return
        }
        if !model.missingFiles(in: dir).isEmpty {
            chat.setEngine(mock)
            await repairModel(model)
            return
        }
        chat.modelStatus = .loading(name: model.name)
        let started = Date()
        do {
            mlx.allowsVision = model.readsImages
            try await mlx.load(modelDirectory: dir, modelID: model.id)
            // Measuring what reasoning costs (Scripts/agent-eval.sh … --eval-thinking).
            if AgentEval.directory != nil, CommandLine.arguments.contains("--eval-thinking") { mlx.enableThinking = true }
            chat.setEngine(mlx)
            chat.modelStatus = .ready(name: model.name)
            Self.log.info("Loaded \(model.id, privacy: .public) in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
        } catch {
            Self.log.error("Loading \(model.id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            chat.setEngine(mock)
            chat.modelStatus = .failed(
                name: model.name, message: Self.damagedModelMessage)
        }
    }

    /// Fetches the files an installed model is missing (installs from before the catalog listed
    /// its config and tokenizer have only the weights), then loads it.
    func repairModel(_ model: CatalogModel) async {
        if prefs.prefs.activeModelID == model.id { chat.modelStatus = .repairing(name: model.name) }
        // Already going, or paused by the user (Resume carries on).
        if downloads.group(model.id)?.isUnfinished == true { return }
        retryActions[model.id] = { [weak self] in Task { await self?.repairModel(model) } }
        downloads.remember(modelRecord(model))
        downloads.run(model.id) { [weak self] in
            guard let self else { return }
            do {
                _ = try await downloads.downloadHuggingFaceModel(model)
                downloads.forget(model.id)
                objectWillChange.send()
                if prefs.prefs.activeModelID == model.id { await warmEngine() }
            } catch {
                guard !DownloadManager.isCancellation(error) else { return }
                Self.log.error("Repairing \(model.id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                if prefs.prefs.activeModelID == model.id {
                    chat.modelStatus = .failed(name: model.name, message: Self.repairOfflineMessage)
                }
            }
        }
    }

    /// Whether an installed model is missing files (shown as "Repair" in Settings).
    func needsRepair(_ model: CatalogModel) -> Bool {
        guard let dir = installedDirectory(for: model) else { return false }
        return !model.missingFiles(in: dir).isEmpty
    }

    // MARK: Downloads

    func getModel(_ model: CatalogModel, activate: Bool = true) {
        guard ModelFit(model).fits else { return }
        if activate { prefs.prefs.activeModelID = model.id }
        // Retry and Resume carry on without switching models again.
        retryActions[model.id] = { [weak self] in self?.getModel(model, activate: false) }
        if prefs.prefs.activeModelID == model.id, installedDirectory(for: model) == nil {
            chat.modelStatus = .downloading(name: model.name, fraction: downloads.group(model.id)?.fraction ?? 0)
        }
        downloads.remember(modelRecord(model))
        downloads.run(model.id) { [weak self] in
            guard let self else { return }
            do {
                let url = try await downloads.downloadHuggingFaceModel(model)
                downloads.forget(model.id)
                objectWillChange.send()
                downloadEnded(model.id)
                if prefs.prefs.activeModelID == model.id {
                    prefs.prefs.activeModelPath = url.path
                    await warmEngine()
                }
            } catch {
                guard !DownloadManager.isCancellation(error) else { return }
                Self.log.error("Downloading \(model.id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                downloadEnded(model.id)
            }
        }
    }

    private func modelRecord(_ model: CatalogModel) -> DownloadRecord {
        DownloadRecord(id: model.id, kind: .model, catalogID: model.id, label: model.name, totalBytes: model.bytes)
    }

    func useModel(_ model: CatalogModel) {
        guard ModelFit(model).fits else { return }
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
            // MapLibrary builds an extracted pack at this staging path (with a .journal beside it).
            let staging = AppPaths.downloads.appendingPathComponent("\(item.id).pmtiles.part")
            downloads.remember(
                DownloadRecord(
                    id: item.id, kind: .library, catalogID: item.id, label: item.name, totalBytes: item.bytes ?? 0,
                    files: [staging.path]))
            downloads.run(item.id) { [weak self] in
                guard let self else { return }
                do {
                    try await maps.install(item, downloads: downloads)
                    downloads.forget(item.id)
                } catch {
                    guard !DownloadManager.isCancellation(error) else { return }
                    Self.log.error("Map \(item.id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                }
                downloadEnded(item.id)
            }
            return
        }
        if item.members != nil, variant == nil {
            // An item made of several files gets them one at a time, each as its own download:
            // the first one not on this Mac, and the next once that one is open.
            guard let next = item.nextMember(existing: { Self.onDisk($0) }) else {
                openMembers(of: item)
                return
            }
            getLibraryItem(item, variant: next)
            return
        }
        let name = variant?.kiwixName ?? item.kiwixName
        guard let name else { return }
        let flavour = variant?.flavour ?? item.flavour ?? ""
        let label = variant?.label.map { "\(item.name) (\($0))" } ?? item.name
        let bytes = variant?.bytes ?? item.bytes ?? 0
        let groupID = variant.map { "\(item.id):\($0.kiwixName)_\($0.flavour)" } ?? item.id
        retryActions[groupID] = { [weak self] in self?.getLibraryItem(item, variant: variant) }
        downloads.remember(
            DownloadRecord(
                id: groupID, kind: .library, catalogID: item.id, kiwixName: variant?.kiwixName,
                flavour: variant?.flavour, label: label, totalBytes: bytes))
        downloads.run(groupID) { [weak self] in
            guard let self else { return }
            // An item made of several goes on to its next file; the queue waits for the last one.
            var continuing = false
            do {
                let url = try await downloads.downloadKiwix(
                    name: name, flavour: flavour, label: label, bytes: bytes, itemID: groupID)
                downloads.forget(groupID)
                try library.open(url: url)
                if item.earlier != nil, url.lastPathComponent.hasPrefix(CatalogZimVariant(kiwixName: name, flavour: flavour, bytes: 0).filePrefix) {
                    removeEarlierEditions(of: item)
                }
                if let opened = item.chooseOne?.values.first(where: { url.lastPathComponent.hasPrefix($0.filePrefix) }) {
                    removeSmallerEditions(of: item, than: opened)
                }
                // The next file of an item made of several. Only once this one is where it's looked
                // for, so a file named unexpectedly can't start the same download again and again.
                if item.members != nil, DownloadManager.existingZim(named: name, flavour: flavour) != nil {
                    continuing = item.nextMember(existing: { Self.onDisk($0) }) != nil
                    getLibraryItem(item)
                }
            } catch {
                guard !DownloadManager.isCancellation(error) else { return }
                Self.log.error("Library \(groupID, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
            if !continuing { downloadEnded(item.id) }
        }
    }

    /// Whether a Library file of a Kiwix name and flavour is on this Mac.
    static func onDisk(_ variant: CatalogZimVariant) -> Bool {
        DownloadManager.existingZim(named: variant.kiwixName, flavour: variant.flavour) != nil
    }

    private func isOpen(_ variants: [CatalogZimVariant]) -> Bool {
        variants.contains { library.item(kiwixName: $0.kiwixName, flavour: $0.flavour) != nil }
    }

    /// Opens the files of an item made of several that are on this Mac but not open yet.
    private func openMembers(of item: CatalogLibraryItem) {
        for member in item.members ?? [] where !isOpen([member]) {
            guard let url = DownloadManager.existingZim(named: member.kiwixName, flavour: member.flavour) else { continue }
            do {
                try library.open(url: url)
            } catch {
                Self.log.error("Opening \(url.lastPathComponent, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Once the current edition is open, an earlier, smaller one (WikiMed's "mini") would only
    /// repeat its search results, so it goes.
    func removeEarlierEditions(of item: CatalogLibraryItem) {
        for old in item.earlier ?? [] {
            if let open = library.item(kiwixName: old.kiwixName, flavour: old.flavour) {
                library.close(id: open.id, deleteFile: true)
            }
            while let file = DownloadManager.existingZim(named: old.kiwixName, flavour: old.flavour) {
                guard (try? FileManager.default.removeItem(at: file)) != nil else { break }
            }
        }
    }

    /// Once a Wikipedia's bigger edition is open, a smaller one (summaries, or text only after
    /// the edition with images) would only repeat it, so it goes: one copy of a Wikipedia.
    func removeSmallerEditions(of item: CatalogLibraryItem, than opened: CatalogZimVariant) {
        for old in (item.chooseOne ?? [:]).values where old.bytes < opened.bytes && old.flavour != opened.flavour {
            if let open = library.item(kiwixName: old.kiwixName, flavour: old.flavour) {
                library.close(id: open.id, deleteFile: true)
            }
            while let file = DownloadManager.existingZim(named: old.kiwixName, flavour: old.flavour) {
                guard (try? FileManager.default.removeItem(at: file)) != nil else { break }
            }
        }
    }

    /// Removes every file of a Library item (all of them, for an item made of several, and an
    /// earlier edition).
    func removeLibraryItem(_ item: CatalogLibraryItem) {
        for edition in item.editions {
            if let open = library.item(kiwixName: edition.kiwixName, flavour: edition.flavour) {
                library.close(id: open.id, deleteFile: true)
            }
            while let file = DownloadManager.existingZim(named: edition.kiwixName, flavour: edition.flavour) {
                guard (try? FileManager.default.removeItem(at: file)) != nil else { break }
            }
        }
        objectWillChange.send()
    }

    // MARK: Pause, resume, cancel

    func pauseDownload(_ id: String) {
        downloads.pause(id)
    }

    func resumeDownload(_ id: String) {
        guard let group = downloads.group(id), group.state == .paused || group.state == .failed else { return }
        retryActions[id]?()
    }

    /// Stops a download and deletes what it downloaded. A model's finished shards go too: they
    /// are no use without the rest.
    func cancelDownload(_ id: String) {
        declineLibraryUpdate(id)
        Task {
            await downloads.cancel(id)
            retryActions[id] = nil
            downloadEnded(catalogID(ofDownload: id))
            if let model = catalog.models.first(where: { $0.id == id }), installedDirectory(for: model) == nil {
                let dir = AppPaths.models.appendingPathComponent(
                    "\(model.id)@\(model.hf.revision.prefix(12))", isDirectory: true)
                try? FileManager.default.removeItem(at: dir)
                if prefs.prefs.activeModelID == model.id {
                    let fallback = catalog.models.first { installedDirectory(for: $0) != nil && ModelFit($0).fits }
                    prefs.prefs.activeModelID = fallback?.id
                    prefs.prefs.activeModelPath = fallback.flatMap { installedDirectory(for: $0)?.path }
                    await warmEngine()
                }
            }
            objectWillChange.send()
        }
    }

    /// Shows the downloads the last run left unfinished as paused, and carries on with the ones
    /// that were going when Almanac quit (not the ones the user paused).
    private func restoreDownloads(resume: Bool) {
        for record in downloads.restore() {
            var action: (() -> Void)?
            switch record.kind {
            case .model:
                if let model = catalog.models.first(where: { $0.id == record.catalogID }), ModelFit(model).fits {
                    action = { [weak self] in self?.getModel(model, activate: false) }
                }
            case .library:
                if record.replaces != nil {
                    // A newer edition of a file on this Mac (`LibraryUpdate`).
                    if let update = restoredLibraryUpdate(record) {
                        action = { [weak self] in self?.startLibraryUpdate(update) }
                    }
                } else if let item = catalog.library.first(where: { $0.id == record.catalogID }) {
                    // A Wikipedia edition, or a file of an item made of several (single items have none).
                    let variant = item.variants.first { $0.kiwixName == record.kiwixName && $0.flavour == record.flavour }
                    // A file that is no longer one of the item's has left the catalog.
                    if item.members == nil || variant != nil {
                        action = { [weak self] in self?.getLibraryItem(item, variant: variant) }
                    }
                }
            }
            guard let action else {
                // Its model or Library item left the catalog.
                if resume {
                    Task { await downloads.cancel(record.id) }
                } else {
                    downloads.groups.removeAll { $0.id == record.id }
                }
                continue
            }
            retryActions[record.id] = action
            if resume && !record.userPaused { action() }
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

    // MARK: Settings dialog

    /// Opens Settings over the main window, at `section` or where it was last left.
    func openSettings(_ section: SettingsSection? = nil) {
        chat.showThreadSearch = false
        withAnimation(DS.Motion.enter) { settings.open(section) }
    }

    /// Help › Acknowledgements: About › Acknowledgements in the Settings dialog.
    func openAcknowledgements() {
        chat.showThreadSearch = false
        withAnimation(DS.Motion.enter) { settings.open(.acknowledgements) }
    }

    /// Esc, ⌘W, the close button or a click outside. Keys snap; the composer gets focus back.
    func closeSettings() {
        guard settings.isOpen else { return }
        DS.Motion.perform(DS.Motion.reveal) { settings.close() }
        chat.composerFocusToken += 1
    }

    func isExpanded(_ list: String) -> Bool { expandedLists.contains(list) }

    func toggleExpanded(_ list: String) {
        if expandedLists.remove(list) == nil { expandedLists.insert(list) }
    }

    func setExpanded(_ lists: Set<String>) { expandedLists = lists }

    /// The Wikipedia language to offer first: the one chosen before, else the Mac's language.
    var suggestedWikipedia: CatalogLibraryItem? {
        let items = ContentSuggestion.wikipedias(in: catalog)
        if let chosen = prefs.prefs.libraryLanguage, let item = items.first(where: { $0.wikipediaLanguage == chosen }) {
            return item
        }
        return ContentSuggestion.wikipedia(in: catalog)
    }

    /// Starts the model, then `library` (in priority order, see `RecommendedLibrary.downloads`)
    /// one at a time through the queue.
    func completeOnboarding(model: CatalogModel, language: String?, library: [LibraryQueue.Entry]) {
        guard ModelFit(model).fits else { return }
        prefs.prefs.activeModelID = model.id
        prefs.prefs.onboardingComplete = true
        if let language { prefs.prefs.libraryLanguage = language }
        if let wiki = library.first(where: { entry in catalog.library.contains { $0.id == entry.id && $0.isWikipedia } }),
            let key = wiki.variant
        {
            prefs.prefs.useTestWikipedia = key == "test"
            if key != "test" { prefs.prefs.wikipediaChoice = key }
        }
        if installedDirectory(for: model) == nil {
            chat.modelStatus = .downloading(name: model.name, fraction: downloads.group(model.id)?.fraction ?? 0)
        } else {
            Task { await warmEngine() }
        }
        libraryQueue = LibraryQueue(entries: [LibraryQueue.Entry(id: model.id)] + library)
        advanceLibraryQueue()
    }

    // MARK: Onboarding's download queue

    /// Library items asked for together (the Map page's "Get maps for your area"), one at a time
    /// through the same queue, ahead of what onboarding hasn't started yet.
    func getLibraryItemsInTurn(_ items: [CatalogLibraryItem]) {
        libraryQueue.putFirst(items.map { LibraryQueue.Entry(id: $0.id) })
        advanceLibraryQueue()
    }

    /// Starts the next of onboarding's downloads when nothing ahead of it is still going.
    private func advanceLibraryQueue() {
        while true {
            let step = libraryQueue.next(isDone: { [self] in !canDownload($0) }, isUnfinished: { [self] in hasUnfinishedDownload($0.id) })
            let pending = libraryQueue.isEmpty ? nil : libraryQueue.entries
            if prefs.prefs.pendingLibrary != pending { prefs.prefs.pendingLibrary = pending }
            guard case .start(let entry) = step else { return }
            if let model = catalog.models.first(where: { $0.id == entry.id }) {
                getModel(model, activate: false)
                return
            }
            if let item = catalog.library.first(where: { $0.id == entry.id }) {
                getLibraryItem(item, variant: libraryVariant(item, key: entry.variant))
                return
            }
            libraryQueue.remove(entry.id)
        }
    }

    /// A download finished, failed or was cancelled: it leaves the queue, and if it was the one
    /// going, the next starts. A failure doesn't hold up the rest.
    private func downloadEnded(_ catalogID: String) {
        guard libraryQueue.contains(catalogID) else { return }
        libraryQueue.remove(catalogID)
        advanceLibraryQueue()
    }

    /// Something left to download: not on this Mac yet, still in the catalog, and this Mac can run it.
    private func canDownload(_ entry: LibraryQueue.Entry) -> Bool {
        if let model = catalog.models.first(where: { $0.id == entry.id }) {
            return ModelFit(model).fits && installedDirectory(for: model) == nil
        }
        guard let item = catalog.library.first(where: { $0.id == entry.id }) else { return false }
        if item.source != "pmtiles", item.kiwixName == nil, item.members == nil, libraryVariant(item, key: entry.variant) == nil {
            return false
        }
        return bytesToDownload(item, variant: entry.variant) > 0
    }

    /// What's left to download of a Library item (a Wikipedia's edition by `chooseOne` key, or
    /// "test"): 0 when it's on this Mac, an earlier edition counting; only the missing files of
    /// an item made of several.
    func bytesToDownload(_ item: CatalogLibraryItem, variant key: String?) -> Int64 {
        if item.source == "pmtiles" { return maps.pack(for: item) != nil ? 0 : max(0, item.bytes ?? 0) }
        return RecommendedLibrary.remainingBytes(of: item, variant: key) { Self.onDisk($0) }
    }

    private func libraryVariant(_ item: CatalogLibraryItem, key: String?) -> CatalogZimVariant? {
        guard let key else { return nil }
        return key == "test" ? item.testVariant : item.chooseOne?[key]
    }

    /// Downloading or paused: a model's download is its id, a Library item's is its id or
    /// "<id>:<edition>".
    private func hasUnfinishedDownload(_ catalogID: String) -> Bool {
        downloads.groups.contains { ($0.id == catalogID || $0.id.hasPrefix(catalogID + ":")) && $0.isUnfinished }
    }

    private func catalogID(ofDownload id: String) -> String {
        String(id.split(separator: ":", maxSplits: 1).first ?? Substring(id))
    }
}
