import Foundation

/// The sheet for copying Almanac to a drive, or installing from one.
enum DriveSheet: Identifiable, Equatable {
    case copy
    case install(DriveSource?, fromOnboarding: Bool)

    var id: String {
        switch self {
        case .copy: "copy"
        case .install: "install"
        }
    }
}

/// Almanac drives: Settings › Library and onboarding open the sheets; items installed from a
/// drive are registered here exactly as finished downloads are.
extension AppState {
    func openDriveCopy() {
        driveSheet = .copy
    }

    /// Install from a drive Almanac found, or with nothing chosen yet.
    func openDriveInstall(_ source: DriveSource? = nil, fromOnboarding: Bool = false) {
        driveSheet = .install(source, fromOnboarding: fromOnboarding)
    }

    /// "Have an Almanac drive?": the open panel first, so choosing the drive grants access
    /// without a permission prompt, then the sheet on what's there.
    func pickDriveToInstall(fromOnboarding: Bool) {
        guard let folder = DriveInstallSession.pickFolder() else { return }
        openDriveInstall(.folder(folder), fromOnboarding: fromOnboarding)
    }

    func closeDriveSheet() {
        driveSheet = nil
        objectWillChange.send()
    }

    func makeDriveCopySession() -> DriveCopySession {
        DriveCopySession(catalog: catalog)
    }

    func makeDriveInstallSession(_ source: DriveSource?, fromOnboarding: Bool) -> DriveInstallSession {
        DriveInstallSession(
            catalog: catalog, paths: DriveImportPaths(root: AppPaths.root), source: source, fromOnboarding: fromOnboarding
        ) { [weak self] item in
            self?.driveItemInstalled(item)
        }
    }

    /// An item from a drive is in place and checked: open it, as a finished download would be.
    func driveItemInstalled(_ item: DriveItem) {
        switch item.group {
        case .models:
            objectWillChange.send()
            if prefs.prefs.activeModelID == item.id { Task { await warmEngine() } }
        case .library:
            guard let catalogItem = catalog.library.first(where: { $0.id == item.id }) else { return }
            for file in item.files where file.kind == .library {
                guard let url = file.destination else { continue }
                do {
                    try library.open(url: url)
                } catch {
                    // Like a download that doesn't open: it stays on disk and the next launch tries again.
                    continue
                }
                let name = url.lastPathComponent
                if catalogItem.earlier != nil, catalogItem.variants.contains(where: { name.hasPrefix($0.filePrefix) }) {
                    removeEarlierEditions(of: catalogItem)
                }
                if let opened = catalogItem.chooseOne?.values.first(where: { name.hasPrefix($0.filePrefix) }) {
                    removeSmallerEditions(of: catalogItem, than: opened)
                }
            }
            objectWillChange.send()
        case .maps:
            maps.refresh()
            maps.controller.reload()
        }
    }

    /// Onboarding after installing from a drive: straight into the app with the drive's model
    /// (this Mac's recommended one if it came, else the largest that fits), the Wikipedia language
    /// that came, and nothing queued to download. Returns false, leaving onboarding open to pick
    /// a model, when no model this Mac can run is installed.
    @discardableResult
    func finishOnboardingFromDrive() -> Bool {
        let installed = Set(catalog.models.filter { installedDirectory(for: $0) != nil }.map(\.id))
        let finish = DriveOnboarding.finish(catalog: catalog, physicalBytes: SystemMemory.physicalBytes, installedModelIDs: installed)
        guard let id = finish.modelID, let model = catalog.models.first(where: { $0.id == id }) else { return false }
        prefs.prefs.activeModelID = model.id
        prefs.prefs.activeModelPath = installedDirectory(for: model)?.path
        if let wiki = ContentSuggestion.wikipedias(in: catalog).first(where: { $0.variants.contains(where: Self.onDisk) }) {
            prefs.prefs.libraryLanguage = wiki.wikipediaLanguage
        }
        prefs.prefs.pendingLibrary = finish.downloads.isEmpty ? nil : finish.downloads
        setExpanded([])
        customizingLibrary = false
        prefs.prefs.onboardingComplete = true
        Task { await warmEngine() }
        return true
    }
}
