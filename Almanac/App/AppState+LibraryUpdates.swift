import Foundation
import os

private let updateLog = Logger(subsystem: "io.github.maxmusing.almanac", category: "library-updates")

/// "Update Library automatically": newer editions of the Library files on this Mac, downloaded
/// through the usual pipeline (SHA-256 required, kiwix.org only, resumable) and swapped in once
/// verified and open. What counts as an update, and when one starts, is `LibraryUpdatePlanner`;
/// the swap and the clean-up after a crash are `LibraryEditionFiles`.
extension AppState {
    // MARK: At launch

    /// Before the Library opens: where an update stopped between moving its file in and removing
    /// the old one, keeps one edition of each file (the newest that opens).
    func recoverLibraryUpdates() {
        let prefixes = catalog.library.filter { $0.source == "kiwix" }.flatMap(\.editions).map(\.filePrefix)
        let zim = library.zim
        let removed = LibraryEditionFiles.recover(library: AppPaths.library, prefixes: prefixes) { url in
            let id = "update-check:" + url.lastPathComponent
            do {
                try zim.openPath(url.path, archiveID: id)
            } catch {
                return false
            }
            zim.closeArchiveID(id)
            return true
        }
        for url in removed {
            updateLog.info("Removed \(url.lastPathComponent, privacy: .public), replaced by a newer edition")
        }
    }

    /// After the downloads are restored: staged Library files no unfinished download lists.
    func removeOrphanedStaging() {
        let referenced = Set(downloads.groups.compactMap { downloads.record($0.id) }.flatMap(\.files))
        for url in LibraryEditionFiles.orphanedStaging(in: AppPaths.downloads, referenced: referenced) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// An update the last run left unfinished, to carry on with; nil when its item has left the
    /// catalog or the file it replaces is gone (removed meanwhile).
    func restoredLibraryUpdate(_ record: DownloadRecord) -> LibraryUpdate? {
        guard let installed = record.replaces, let item = catalog.library.first(where: { $0.id == record.catalogID }),
            let variant = item.editions.first(where: { $0.kiwixName == record.kiwixName && $0.flavour == (record.flavour ?? "") }),
            FileManager.default.fileExists(atPath: AppPaths.library.appendingPathComponent(installed).path)
        else { return nil }
        return LibraryUpdate(
            itemID: item.id, variant: variant, installedFile: installed, newFile: record.sourceURL?.lastPathComponent ?? "",
            bytes: record.totalBytes)
    }

    // MARK: Checking

    /// Asks Kiwix at launch and then once a day, and starts what may start by itself, checking
    /// every hour (for a connection, space, or the end of an answer or another download).
    func startLibraryUpdates() {
        libraryUpdateTask?.cancel()
        libraryUpdateTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                await self?.libraryUpdateTick()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    func libraryUpdateTick(now: Date = Date()) async {
        guard prefs.prefs.onboardingComplete, prefs.prefs.pendingLibrary == nil else { return }
        if LibraryUpdatePlanner.isCheckDue(lastCheck: prefs.prefs.lastLibraryUpdateCheck, now: now), NetworkMonitor.shared.isOnline {
            await checkLibraryUpdates(now: now)
        }
        startPlannedLibraryUpdates()
    }

    /// Asks Kiwix for the newest file of each catalog Library file on this Mac (one small OPDS
    /// request each, the lookup Get uses) and keeps the newer editions in `libraryUpdates`.
    /// With the setting off this still runs, so Settings can offer Update; nothing downloads.
    func checkLibraryUpdates(now: Date) async {
        let installed = LibraryUpdatePlanner.installed(catalog: catalog, files: LibraryEditionFiles.files(in: AppPaths.library))
        var newest: [String: String] = [:]
        var answered = installed.isEmpty
        for file in installed {
            if Task.isCancelled { return }
            do {
                let found = try await DownloadManager.resolveKiwixURL(
                    name: file.variant.kiwixName, flavour: file.variant.flavour, session: .shared)
                newest[file.variant.filePrefix] = found.file.lastPathComponent
                answered = true
            } catch {
                updateLog.error("Looking up \(file.fileName, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
        }
        libraryUpdates = LibraryUpdatePlanner.available(installed: installed, newest: newest)
        // Every lookup failing (the connection dropped) tries again within the hour.
        if answered { prefs.prefs.lastLibraryUpdateCheck = now }
    }

    /// Starts the updates that may start by themselves now (`LibraryUpdatePlanner.plan`).
    func startPlannedLibraryUpdates() {
        let network = NetworkMonitor.shared
        let idle = LibraryUpdatePlanner.Idle(
            online: network.isOnline, metered: network.isMetered, generating: chat.isGenerating,
            downloading: downloads.groups.contains(where: \.isActive),
            onboarding: !prefs.prefs.onboardingComplete || prefs.prefs.pendingLibrary != nil)
        let busy = Set(downloads.groups.filter { $0.state != .done }.map { String($0.id.split(separator: ":").first ?? "") })
        let plan = LibraryUpdatePlanner.plan(
            available: libraryUpdates, autoUpdate: prefs.prefs.autoUpdateLibrary, idle: idle, busyItems: busy,
            declined: Set(prefs.prefs.declinedLibraryUpdates ?? []), freeBytes: SystemMemory.freeDiskBytes)
        for update in plan { startLibraryUpdate(update) }
    }

    // MARK: Updating

    /// Newer editions of an item's files, for Update in Settings › Library.
    func availableUpdates(for item: CatalogLibraryItem) -> [LibraryUpdate] {
        libraryUpdates.filter { $0.itemID == item.id }
    }

    /// Whether Update in Settings can start: a newer edition that fits beside the one in use.
    func canUpdate(_ item: CatalogLibraryItem) -> Bool {
        let free = SystemMemory.freeDiskBytes
        return availableUpdates(for: item).contains { LibraryUpdatePlanner.fits($0, freeBytes: free) }
    }

    /// Update in Settings: the item's newer editions that fit, through the same download as
    /// automatic ones. The user asked, so an edition they cancelled before is fine.
    func updateLibraryItem(_ item: CatalogLibraryItem) {
        let free = SystemMemory.freeDiskBytes
        for update in availableUpdates(for: item) where LibraryUpdatePlanner.fits(update, freeBytes: free) {
            startLibraryUpdate(update)
        }
    }

    /// Downloads a newer edition next to the one in use and swaps it in once it's verified and
    /// opens. It shows in the sidebar and Settings like any download of the item.
    func startLibraryUpdate(_ update: LibraryUpdate) {
        guard let item = catalog.library.first(where: { $0.id == update.itemID }) else { return }
        let id = update.groupID
        let variant = update.variant
        let label = variant.label.map { "\(item.name) (\($0))" } ?? item.name
        retryActions[id] = { [weak self] in self?.startLibraryUpdate(update) }
        downloads.remember(
            DownloadRecord(
                id: id, kind: .library, catalogID: item.id, kiwixName: variant.kiwixName, flavour: variant.flavour,
                label: label, totalBytes: update.bytes, replaces: update.installedFile))
        downloads.run(id) { [weak self] in
            guard let self else { return }
            do {
                let staged = try await downloads.downloadKiwix(
                    name: variant.kiwixName, flavour: variant.flavour, label: label, bytes: update.bytes, itemID: id, update: true)
                finishLibraryUpdate(update, staged: staged)
            } catch {
                guard !DownloadManager.isCancellation(error) else { return }
                updateLog.error("Update \(id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func finishLibraryUpdate(_ update: LibraryUpdate, staged: URL) {
        let outcome = LibraryEditionFiles.replace(
            old: AppPaths.library.appendingPathComponent(update.installedFile), staged: staged, prefix: update.variant.filePrefix,
            library: AppPaths.library,
            open: { try library.open(url: $0) },
            closeOld: { library.close(id: $0.deletingPathExtension().lastPathComponent, deleteFile: false) })
        updateLog.info("Update \(update.groupID, privacy: .public): \(String(describing: outcome), privacy: .public)")
        if outcome != .keptOld { libraryUpdates.removeAll { $0.groupID == update.groupID } }
        objectWillChange.send()
    }

    /// The user cancelled an update: that edition never starts by itself again (Update still can).
    func declineLibraryUpdate(_ downloadID: String) {
        guard LibraryUpdate.isUpdateDownload(downloadID) else { return }
        let known = libraryUpdates.first { $0.groupID == downloadID }?.newFile
        guard let file = known ?? downloads.record(downloadID)?.sourceURL?.lastPathComponent, !file.isEmpty else { return }
        var declined = prefs.prefs.declinedLibraryUpdates ?? []
        guard !declined.contains(file) else { return }
        declined.append(file)
        prefs.prefs.declinedLibraryUpdates = declined
    }
}
