import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The sections of the Settings dialog (SettingsDialog.swift): Models, Library, Maps and Memory
// here, Updates and About in AboutSettings.swift.

// MARK: - Shared rows

/// Grouped list card: rows separated by inset hairlines.
struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            _VariadicView.Tree(DividedLayout()) { content() }
        }
        .cardSurface()
    }

    private struct DividedLayout: _VariadicView_MultiViewRoot {
        func body(children: _VariadicView.Children) -> some View {
            let last = children.last?.id
            ForEach(children) { child in
                child
                if child.id != last {
                    Rectangle().fill(DS.Color.borderLight).frame(height: 1).padding(.leading, 16)
                }
            }
        }
    }
}

struct SettingsRow<Trailing: View>: View {
    let title: String
    var badge: String?
    var subtitle: String?
    var subtitleTone: Color = DS.Color.textSecondary
    var progress: Double?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(DS.Font.calloutMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                    if let badge { Badge(text: badge) }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(DS.Font.caption.monospacedDigit())
                        .foregroundStyle(subtitleTone)
                        .lineLimit(2)
                }
                if let progress {
                    ThinProgressBar(value: progress, height: 3)
                        .frame(maxWidth: 260)
                        .padding(.top, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 56)
    }
}

struct PaneFooter: View {
    let text: String
    var body: some View {
        Text(text)
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.top, 10)
    }
}

private struct InUseLabel: View {
    var body: some View {
        HStack(spacing: 5) {
            Icon(.check, size: DS.IconSize.xs, weight: .bold)
            Text("In use")
        }
        .font(DS.Font.uiMedium)
        .foregroundStyle(DS.Color.textSecondary)
        .padding(.horizontal, 10)
    }
}

// MARK: - Models

struct ModelsPane: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var prefs: PreferencesStore
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        let recommended = CatalogStore.recommendedModel(forMemoryGB: SystemMemory.totalGB, catalog: app.catalog)
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                ForEach(CatalogStore.offeredModels(catalog: app.catalog) { app.installedDirectory(for: $0) != nil }) { model in
                    row(model, recommended: model.id == recommended.id)
                }
            }
            PaneFooter(
                text:
                    "Models run entirely on this Mac. Larger models give better answers but need more memory. This Mac has \(SystemMemory.totalGB) GB."
            )
        }
    }

    @ViewBuilder private func row(_ model: CatalogModel, recommended: Bool) -> some View {
        let active = prefs.prefs.activeModelID == model.id
        let installed = app.installedDirectory(for: model) != nil
        let group = downloads.group(model.id)

        let fit = ModelFit(model)

        if let group, group.isUnfinished {
            SettingsRow(title: model.name, subtitle: group.statusText, progress: group.barFraction) {
                DownloadRowControls(group: group)
            }
        } else if let group, group.state == .failed {
            SettingsRow(
                title: model.name, subtitle: group.error ?? "The download didn't finish.",
                subtitleTone: DS.Color.danger
            ) {
                HStack(spacing: 6) {
                    Button("Retry") { app.retryDownload(model.id) }
                        .buttonStyle(SecondaryButtonStyle())
                    DownloadCancelButton(ids: [group.id])
                }
            }
        } else if !fit.fits {
            // Too big for this Mac's memory: it would crash while loading.
            SettingsRow(title: model.name, subtitle: fit.message, subtitleTone: DS.Color.warning) {
                if installed && !active {
                    removeModelMenu(model)
                } else if !installed {
                    Button("Get") {}
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(true)
                }
            }
        } else if installed && app.needsRepair(model) {
            SettingsRow(
                title: model.name, badge: recommended ? "Recommended" : nil,
                subtitle: "Some of its files are missing. Repair downloads only those.", subtitleTone: DS.Color.danger
            ) {
                Button("Repair") { Task { await app.repairModel(model) } }
                    .buttonStyle(SecondaryButtonStyle())
            }
        } else {
            SettingsRow(
                title: model.name,
                badge: recommended ? "Recommended" : nil,
                subtitle: installed ? "On this Mac · \(Format.bytes(model.bytes))" : "\(Format.bytes(model.bytes)) download"
            ) {
                if active && installed {
                    InUseLabel()
                } else if installed {
                    HStack(spacing: 6) {
                        Button("Use") { app.useModel(model) }
                            .buttonStyle(SecondaryButtonStyle())
                        removeModelMenu(model)
                    }
                } else {
                    Button("Get") { app.getModel(model) }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private func removeModelMenu(_ model: CatalogModel) -> some View {
        Menu {
            Button("Remove from This Mac", role: .destructive) { app.removeModel(model) }
        } label: {
            Icon(.dotsThree, size: DS.IconSize.m, weight: .bold)
                .foregroundStyle(DS.Color.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More for \(model.name)")
    }
}

// MARK: - Library

struct LibraryPane: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var prefs: PreferencesStore
    /// Downloads as items: an item made of several files is one row.
    @EnvironmentObject private var activity: DownloadActivity
    @EnvironmentObject private var library: LibraryService
    @Environment(\.motionReduced) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wikipediaSection

            SettingsGroup {
                ForEach(app.catalog.library.filter { $0.source == "kiwix" && !$0.isWikipedia && $0.group == nil }) { item in
                    row(item)
                }
                ForEach(otherItems, id: \.id) { other in
                    SettingsRow(title: library.displayName(archiveID: other.id), subtitle: library.edition(archiveID: other.id)) {
                        removeMenu(id: other.id)
                    }
                }
            }
            .padding(.top, 18)

            Button {
                pickZim()
            } label: {
                HStack(spacing: 6) {
                    Icon(.plus, size: DS.IconSize.s)
                    Text("Add a file…")
                }
            }
            .buttonStyle(GhostButtonStyle())
            .padding(.top, 8)

            ForEach(app.catalog.libraryGroups, id: \.self) { group in
                groupSection(group)
            }

            SettingsGroup {
                SettingsRow(
                    title: "Update Library automatically",
                    subtitle: "Keeps your Library up to date when you're online."
                ) {
                    Toggle("Update Library automatically", isOn: $prefs.prefs.autoUpdateLibrary)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }
            }
            .padding(.top, 18)

            DriveSettingsSection(drives: app.drives)
                .padding(.top, 24)

            PaneFooter(text: "\(Format.bytes(SystemMemory.freeDiskBytes)) free on this Mac.")
        }
    }

    /// Wikipedias on this Mac or on their way, and the suggested language; the other
    /// languages behind "Other languages".
    @ViewBuilder private var wikipediaSection: some View {
        let all = ContentSuggestion.wikipedias(in: app.catalog)
        let suggested = app.suggestedWikipedia?.id
        let shown = all.filter { $0.id == suggested || installed($0) != nil || activeDownload($0) != nil }
        let others = all.filter { item in !shown.contains { $0.id == item.id } }
        let open = app.isExpanded(ShowMoreList.settingsLanguages)

        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Wikipedia")
                .padding(.leading, 4)
            SettingsGroup {
                ForEach(shown) { row($0, suggested: $0.id == suggested) }
            }
            if open {
                SettingsGroup {
                    ForEach(others) { row($0) }
                }
                .transition(.nudge(y: -DS.Motion.nudge, reduced: reduced))
            }
            if !others.isEmpty {
                DisclosureButton(title: "Other languages", expanded: open) { app.toggleExpanded(ShowMoreList.settingsLanguages) }
            }
        }
    }

    /// A section of catalog items after the main list, e.g. "Know-how".
    private func groupSection(_ group: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: CatalogLibraryItem.groupTitle(group))
                .padding(.leading, 4)
            SettingsGroup {
                ForEach(app.catalog.library.filter { $0.source == "kiwix" && $0.group == group }) { item in
                    row(item)
                }
            }
        }
        .padding(.top, 24)
    }

    /// Open archives that aren't in the catalog, e.g. ZIMs the user added.
    private var otherItems: [(id: String, title: String, path: URL)] {
        library.openItems.filter { open in
            !app.catalog.library.contains { item in archives(item).contains { $0.id == open.id } }
        }
    }

    /// The open archives of an item: its editions or files, and an earlier edition.
    private func archives(_ item: CatalogLibraryItem) -> [(id: String, title: String, path: URL)] {
        item.editions.compactMap { library.item(kiwixName: $0.kiwixName, flavour: $0.flavour) }
    }

    private func installed(_ item: CatalogLibraryItem) -> (id: String, title: String, path: URL)? {
        archives(item).first
    }

    private func isOpen(_ variant: CatalogZimVariant) -> Bool {
        library.item(kiwixName: variant.kiwixName, flavour: variant.flavour) != nil
    }

    /// Its download, if one is going, paused or failed: all of its files together, for an item
    /// made of several.
    private func activeDownload(_ item: CatalogLibraryItem) -> ItemDownload? {
        activity.item(item.id).flatMap { $0.state == .done ? nil : $0 }
    }

    private func preferredVariant(_ item: CatalogLibraryItem) -> CatalogZimVariant? {
        guard let choices = item.chooseOne else { return nil }
        if prefs.prefs.useTestWikipedia, let test = item.testVariant { return test }
        return choices[prefs.prefs.wikipediaChoice] ?? choices[item.default ?? "text"] ?? item.testVariant
    }

    /// A Wikipedia's row is named by its language ("Deutsch"), with English second.
    private func title(_ item: CatalogLibraryItem) -> String {
        item.isWikipedia ? LanguageName.native(item.wikipediaLanguage) : item.name
    }

    @ViewBuilder private func row(_ item: CatalogLibraryItem, suggested: Bool = false) -> some View {
        let download = activeDownload(item)
        let state = item.installState { isOpen($0) }
        if let download, download.isUnfinished {
            SettingsRow(title: title(item), subtitle: download.statusText, progress: download.barFraction) {
                DownloadRowControls(group: download.group)
            }
        } else if let download, download.state == .failed {
            SettingsRow(
                title: title(item), subtitle: download.error ?? "The download didn't finish.", subtitleTone: DS.Color.danger
            ) {
                HStack(spacing: 6) {
                    Button("Retry") { for id in download.groupIDs { app.retryDownload(id) } }
                        .buttonStyle(SecondaryButtonStyle())
                    DownloadCancelButton(ids: download.groupIDs)
                }
            }
        } else if case .partial = state {
            // A download stopped between its files: Get fetches the rest.
            SettingsRow(title: title(item), subtitle: "Partly downloaded · \(Format.bytes(state.missingBytes)) to go") {
                HStack(spacing: 6) {
                    Button("Get") { app.getLibraryItem(item) }
                        .buttonStyle(SecondaryButtonStyle())
                    removeMenu(item)
                }
            }
        } else if case .earlier = state, let open = installed(item) {
            // A smaller edition from before (WikiMed's "mini"): it works, and the current one is offered.
            SettingsRow(title: title(item), subtitle: "Smaller edition · Full version \(Format.bytes(item.bytes ?? 0))") {
                HStack(spacing: 6) {
                    Button("Get full version") { app.getLibraryItem(item) }
                        .buttonStyle(SecondaryButtonStyle())
                    removeMenu(id: open.id)
                }
            }
        } else if item.members != nil, state == .installed {
            SettingsRow(title: title(item), subtitle: withUpdate(Format.bytes(fileBytes(archives(item))), item)) {
                HStack(spacing: 6) {
                    updateButton(item)
                    removeMenu(item)
                }
            }
        } else if let open = installed(item) {
            SettingsRow(title: title(item), subtitle: withUpdate(subtitle(for: item, open: open), item)) {
                HStack(spacing: 6) {
                    updateButton(item)
                    if item.required {
                        Text("On this Mac")
                            .font(DS.Font.ui)
                            .foregroundStyle(DS.Color.textTertiary)
                            .padding(.horizontal, 10)
                    } else {
                        removeMenu(id: open.id)
                    }
                }
            }
        } else {
            let variant = preferredVariant(item)
            let bytes = variant?.bytes ?? item.bytes ?? 0
            let english = item.isWikipedia ? LanguageName.english(item.wikipediaLanguage) : nil
            let about = english == title(item) ? nil : english ?? item.description
            SettingsRow(
                title: title(item), badge: suggested ? "Suggested" : nil,
                subtitle: [about, bytes > 0 ? Format.bytes(bytes) : nil].compactMap { $0 }.joined(separator: " · ")
            ) {
                Button("Get") { app.getLibraryItem(item, variant: variant) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func subtitle(for item: CatalogLibraryItem, open: (id: String, title: String, path: URL)) -> String {
        library.edition(archiveID: open.id)
    }

    /// "November 2025 edition · 1.1 GB · Update available" when Kiwix has a newer edition.
    private func withUpdate(_ subtitle: String, _ item: CatalogLibraryItem) -> String {
        app.availableUpdates(for: item).isEmpty ? subtitle : [subtitle, "Update available"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Update, when Kiwix has a newer edition: it downloads beside the one in use, which stays
    /// until the new one is ready (the same as "Update Library automatically" does by itself).
    @ViewBuilder private func updateButton(_ item: CatalogLibraryItem) -> some View {
        if !app.availableUpdates(for: item).isEmpty {
            let fits = app.canUpdate(item)
            Button("Update") { app.updateLibraryItem(item) }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(!fits)
                .help(fits ? "Get the new edition. This one stays until it's ready." : "Not enough space for the new edition.")
        }
    }

    /// What the files of an item made of several take up on disk.
    private func fileBytes(_ archives: [(id: String, title: String, path: URL)]) -> Int64 {
        archives.reduce(0) { total, archive in
            total + Int64((try? archive.path.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    private func removeMenu(id: String) -> some View {
        removeMenu(name: library.displayName(archiveID: id)) { library.close(id: id, deleteFile: true) }
    }

    /// Remove for a catalog item: all of its files.
    private func removeMenu(_ item: CatalogLibraryItem) -> some View {
        removeMenu(name: item.name) { app.removeLibraryItem(item) }
    }

    private func removeMenu(name: String, remove: @escaping () -> Void) -> some View {
        Menu {
            Button("Remove from This Mac", role: .destructive, action: remove)
        } label: {
            Icon(.dotsThree, size: DS.IconSize.m, weight: .bold)
                .foregroundStyle(DS.Color.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More for \(name)")
    }

    private func pickZim() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "zim")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            try? library.open(url: url)
        }
    }
}

// MARK: - Maps

/// Map packs: on this Mac or on their way, the world map and the suggested region, and every
/// other region behind "More regions".
struct MapsPane: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MapPackList(list: ShowMoreList.settingsMaps)
            PaneFooter(text: "Maps work without the internet. \(Format.bytes(SystemMemory.freeDiskBytes)) free on this Mac.")
        }
    }
}

// MARK: - Memory

struct MemoryPane: View {
    @EnvironmentObject private var chat: ChatController
    @State private var facts: [MemoryFact] = []
    @State private var newFact = ""
    @FocusState private var addFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Almanac remembers these things about you and uses them in every chat. They never leave this Mac.")
                .font(DS.Font.callout)
                .foregroundStyle(DS.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 16)

            SettingsGroup {
                ForEach(facts) { fact in
                    FactRow(text: fact.text) { delete(fact) }
                }
                HStack(spacing: 10) {
                    Icon(.plus, size: DS.IconSize.s)
                        .foregroundStyle(DS.Color.textTertiary)
                    TextField("Add something to remember", text: $newFact)
                        .textFieldStyle(.plain)
                        .font(DS.Font.callout)
                        .focused($addFocused)
                        .onSubmit(add)
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
            }

            if !facts.isEmpty {
                Button("Forget everything", role: .destructive) {
                    facts = []
                    try? chat.db.setMemoryFacts([])
                }
                .buttonStyle(GhostButtonStyle(foreground: DS.Color.danger))
                .padding(.top, 8)
            }
        }
        .onAppear { facts = (try? chat.db.memoryFacts()) ?? [] }
        .onReceive(NotificationCenter.default.publisher(for: .memoryDidChange)) { _ in
            facts = (try? chat.db.memoryFacts()) ?? []
        }
    }

    private func add() {
        let text = MemoryTools.clean(newFact)
        // A full memory doesn't take more, like an empty field doesn't.
        guard !text.isEmpty, facts.count < MemoryTools.maxFacts else { return }
        facts.append(MemoryFact(id: UUID().uuidString, text: text, createdAt: Date()))
        try? chat.db.setMemoryFacts(facts)
        newFact = ""
        addFocused = true
    }

    private func delete(_ fact: MemoryFact) {
        facts.removeAll { $0.id == fact.id }
        try? chat.db.setMemoryFacts(facts)
    }
}

private struct FactRow: View {
    let text: String
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Text(text)
                .font(DS.Font.callout)
                .foregroundStyle(DS.Color.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            IconButton(icon: .trash, help: "Forget", size: 26, iconSize: DS.IconSize.s, action: onDelete)
                .opacity(hovering ? 1 : 0)
                .animation(DS.Motion.reveal, value: hovering)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .pointerHover($hovering)
    }
}
