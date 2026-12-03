import AppKit
import Foundation

/// Speed and time left for a copy, from the same smoothing downloads use (`DownloadETA`).
struct DriveRate {
    private var eta = DownloadETA()

    mutating func restart() { eta = DownloadETA() }

    mutating func sample(_ progress: DriveCopyProgress, at now: Date = Date()) {
        eta.sample(downloaded: progress.doneBytes, total: progress.totalBytes, at: now)
    }

    /// "About 12 min left", once the speed has settled.
    var timeLeft: String? { eta.label }

    /// "120.0 MB/s", once the speed has settled.
    var speed: String? { eta.measuredBytesPerSecond.map { "\(Format.bytes(Int64($0)))/s" } }
}

/// Keeps the Mac from sleeping (and Almanac out of App Nap) while a drive copy runs.
@MainActor
struct DriveKeepAwake {
    private var activity: (any NSObjectProtocol)?

    mutating func begin(_ reason: String) {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
    }

    mutating func end() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

// MARK: - Copy Almanac to a drive

@MainActor
final class DriveCopySession: ObservableObject {
    enum Step: Equatable {
        case chooseDrive
        case chooseContents
        case copying
        case done(DriveExportResult)
        case failed(String)
    }

    @Published var step: Step = .chooseDrive
    /// External drives plugged in now, each with why Almanac can't copy to it, if it can't.
    @Published private(set) var drives: [(volume: DriveVolume, problem: DriveTargetProblem?)] = []
    @Published var driveProblem: String?
    @Published private(set) var volume: DriveVolume?
    @Published private(set) var items: [DriveItem] = []
    @Published var selected: Set<String> = []
    @Published private(set) var progress: DriveCopyProgress?
    @Published private(set) var timeLeft: String?
    @Published private(set) var speed: String?
    /// Said on the contents step after a cancel: carrying on is possible.
    @Published private(set) var note: String?

    private let catalog: Catalog
    private let root: URL
    private let volumes: any DriveVolumeInspecting
    private let appBundle: URL
    private let runner: any DriveProcessRunning
    private var target: URL?
    private var existing = DriveExisting()
    private var imageBytes: Int64 = 0
    private var task: Task<Void, Never>?
    private var rate = DriveRate()
    private var awake = DriveKeepAwake()
    private var lastUpdate = Date.distantPast

    init(
        catalog: Catalog, root: URL = AppPaths.root, volumes: any DriveVolumeInspecting = SystemDriveVolumes(),
        appBundle: URL = Bundle.main.bundleURL, runner: any DriveProcessRunning = SystemProcessRunner()
    ) {
        self.catalog = catalog
        self.root = root
        self.volumes = volumes
        self.appBundle = appBundle
        self.runner = runner
        loadDrives()
    }

    var isBusy: Bool { step == .copying }

    func loadDrives() {
        let data = try? volumes.volume(containing: root)
        drives = volumes.mountedVolumes().map { ($0, DriveTarget.problem(with: $0, dataVolume: data)) }
    }

    /// A drive or a folder on one, picked in the open panel.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.message = "Choose an external drive for Almanac and your Library."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        use(folder: url)
    }

    func use(folder: URL) {
        driveProblem = nil
        let data = try? volumes.volume(containing: root)
        let chosen: DriveVolume
        do {
            chosen = try volumes.volume(containing: folder)
        } catch {
            driveProblem = DriveError.describe(error, side: .toDrive)
            return
        }
        if let problem = DriveTarget.problem(with: chosen, dataVolume: data) {
            driveProblem = problem.message
            return
        }
        target = folder
        volume = chosen
        items = DriveInventory.installed(catalog: catalog, root: root)
        selected = Set(items.map(\.id))
        imageBytes = DriveDiskImage.estimatedBytes(app: appBundle)
        readExisting()
        note = nil
        step = .chooseContents
    }

    private var libraryFolder: URL? {
        target?.appendingPathComponent(DriveLocator.driveFolderName, isDirectory: true)
            .appendingPathComponent(DriveLocator.libraryFolderName, isDirectory: true)
    }

    private func readExisting() {
        guard let libraryFolder else { return }
        existing = DriveExisting.read(libraryFolder: libraryFolder)
        existing.notePartials(of: items.flatMap(\.files), libraryFolder: libraryFolder)
    }

    var selectedItems: [DriveItem] { items.filter { selected.contains($0.id) } }

    func toggle(_ id: String) {
        if selected.remove(id) == nil { selected.insert(id) }
    }

    var space: DriveSpace {
        let free = volume.flatMap { try? volumes.volume(containing: $0.mountPoint).freeBytes } ?? volume?.freeBytes ?? 0
        let sameApp = existing.diskImage != nil && existing.appVersion == AboutAlmanac.version && existing.appBuild == AboutAlmanac.build
        return DriveSpace.forExport(
            files: DriveSelection.files(of: selectedItems), onDrive: existing, freeBytes: free, diskImageBytes: sameApp ? 0 : imageBytes)
    }

    func back() {
        step = .chooseDrive
        loadDrives()
    }

    func start() {
        guard let target, task == nil else { return }
        let exporter = DriveExporter(
            target: target, appBundle: appBundle, appVersion: AboutAlmanac.version, appBuild: AboutAlmanac.build,
            diskImage: DriveDiskImage(runner: runner),
            workFolder: FileManager.default.temporaryDirectory.appendingPathComponent("almanac-drive-\(UUID().uuidString)", isDirectory: true))
        let chosen = selectedItems
        rate.restart()
        progress = nil
        timeLeft = nil
        speed = nil
        note = nil
        step = .copying
        awake.begin("Copying Almanac to a drive")
        // Holds the session until the copy ends, which clears `task`.
        task = Task {
            do {
                let result = try await exporter.run(items: chosen) { progress in
                    Task { @MainActor in self.update(progress) }
                }
                finish(.done(result))
            } catch {
                finish(DriveError.isCancellation(error) ? nil : .failed(DriveError.describe(error, side: .toDrive)))
            }
        }
    }

    func cancel() { task?.cancel() }

    private func update(_ progress: DriveCopyProgress) {
        guard step == .copying else { return }
        rate.sample(progress)
        let now = Date()
        guard progress.phase != self.progress?.phase || progress.item != self.progress?.item || now.timeIntervalSince(lastUpdate) > 0.2
        else { return }
        lastUpdate = now
        self.progress = progress
        timeLeft = rate.timeLeft
        speed = rate.speed
    }

    /// Nil: cancelled, back to the contents with what's on the drive now.
    private func finish(_ outcome: Step?) {
        task = nil
        awake.end()
        if let outcome {
            step = outcome
        } else {
            readExisting()
            note = "Stopped. Copy again to carry on where it left off."
            step = .chooseContents
        }
    }

    func revealInFinder() {
        guard case .done(let result) = step else { return }
        NSWorkspace.shared.activateFileViewerSelecting([result.folder])
    }
}

// MARK: - Install from a drive

/// Where an install sheet starts: a drive Almanac found, a folder the user picked, or nothing yet.
enum DriveSource: Equatable, Sendable {
    case library(URL)
    case folder(URL)
}

@MainActor
final class DriveInstallSession: ObservableObject {
    enum Step: Equatable {
        case choose
        case reading
        case review
        case installing
        case done(DriveImportResult)
        case failed(String)
    }

    @Published var step: Step = .choose
    @Published private(set) var offer: DriveOffer?
    @Published var selected: Set<String> = []
    @Published var problem: String?
    @Published private(set) var progress: DriveCopyProgress?
    @Published private(set) var timeLeft: String?
    @Published private(set) var speed: String?
    @Published private(set) var note: String?

    let fromOnboarding: Bool
    private let catalog: Catalog
    private let paths: DriveImportPaths
    private let physicalBytes: UInt64
    private let freeBytes: () -> Int64
    private let register: @MainActor (DriveItem) -> Void
    private var task: Task<Void, Never>?
    private var rate = DriveRate()
    private var awake = DriveKeepAwake()
    private var lastUpdate = Date.distantPast

    init(
        catalog: Catalog, paths: DriveImportPaths, physicalBytes: UInt64 = SystemMemory.physicalBytes,
        freeBytes: @escaping () -> Int64 = { SystemMemory.freeDiskBytes }, source: DriveSource?, fromOnboarding: Bool,
        register: @escaping @MainActor (DriveItem) -> Void
    ) {
        self.catalog = catalog
        self.paths = paths
        self.physicalBytes = physicalBytes
        self.freeBytes = freeBytes
        self.fromOnboarding = fromOnboarding
        self.register = register
        switch source {
        case .library(let url): load(url)
        case .folder(let url): open(folder: url)
        case nil: break
        }
    }

    var isBusy: Bool { step == .installing || step == .reading }

    /// The drive, or its Almanac Drive folder, picked in the open panel (no permission prompt).
    func chooseFolder() {
        guard let url = Self.pickFolder() else { return }
        open(folder: url)
    }

    static func pickFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.message = "Choose the Almanac drive, or its Almanac Drive folder."
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }

    func open(folder: URL) {
        guard let library = DriveLocator.libraryFolder(in: folder) else {
            problem = "There's no finished Almanac Library there. Choose the drive itself, or its Almanac Drive folder."
            step = .choose
            return
        }
        load(library)
    }

    func load(_ library: URL) {
        problem = nil
        step = .reading
        let catalog = catalog
        let paths = paths
        let memory = physicalBytes
        task = Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { () -> Result<DriveOffer, Error> in
                Result { try DriveImportPlanner.offer(libraryFolder: library, catalog: catalog, paths: paths, physicalBytes: memory) }
            }.value
            guard let self else { return }
            self.task = nil
            switch read {
            case .success(let offer):
                self.offer = offer
                self.selected = DriveImportPlanner.defaultSelection(offer, freeBytes: self.freeBytes())
                self.step = .review
            case .failure(let error):
                self.problem = DriveError.describe(error, side: .fromDrive)
                self.step = .choose
            }
        }
    }

    var items: [DriveItem] { offer?.items ?? [] }
    var selectedItems: [DriveItem] { items.filter { selected.contains($0.id) && $0.selectable } }

    func toggle(_ id: String) {
        guard items.first(where: { $0.id == id })?.selectable == true else { return }
        if selected.remove(id) == nil { selected.insert(id) }
    }

    var space: DriveSpace { DriveImportPlanner.space(for: selectedItems, freeBytes: freeBytes()) }

    func start() {
        guard let offer, task == nil else { return }
        let importer = DriveImporter(paths: paths, catalog: catalog, libraryFolder: offer.libraryFolder)
        let chosen = selectedItems
        rate.restart()
        progress = nil
        timeLeft = nil
        speed = nil
        note = nil
        step = .installing
        awake.begin("Installing a Library from a drive")
        // Holds the session until the install ends, which clears `task`.
        task = Task {
            do {
                let result = try await importer.run(
                    items: chosen,
                    progress: { progress in Task { @MainActor in self.update(progress) } },
                    installed: { item in await self.installed(item) })
                finish(.done(result))
            } catch {
                finish(DriveError.isCancellation(error) ? nil : .failed(DriveError.describe(error, side: .fromDrive)))
            }
        }
    }

    func cancel() { task?.cancel() }

    private func installed(_ item: DriveItem) { register(item) }

    private func update(_ progress: DriveCopyProgress) {
        guard step == .installing else { return }
        rate.sample(progress)
        let now = Date()
        guard progress.phase != self.progress?.phase || progress.item != self.progress?.item || now.timeIntervalSince(lastUpdate) > 0.2
        else { return }
        lastUpdate = now
        self.progress = progress
        timeLeft = rate.timeLeft
        speed = rate.speed
    }

    private func finish(_ outcome: Step?) {
        task = nil
        awake.end()
        if let outcome {
            step = outcome
        } else if let offer {
            // What's installed now no longer shows as to install.
            load(offer.libraryFolder)
            note = "Stopped. Install again to carry on where it left off."
        }
    }
}
