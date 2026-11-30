import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.motionReduced) private var reduced

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPane.allCases) { pane in
                    PaneRow(pane: pane, selected: app.settingsPane == pane) {
                        app.settingsPane = pane
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.top, 48)
            .frame(width: 190)
            .frame(maxHeight: .infinity)
            .background(DS.Color.surfaceSecondary)
            .overlay(alignment: .trailing) {
                Rectangle().fill(DS.Color.borderLight).frame(width: 1)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(app.settingsPane.title)
                            .font(DS.Font.title)
                            .foregroundStyle(DS.Color.textPrimary)
                            .padding(.bottom, 18)
                        switch app.settingsPane {
                        case .models: ModelsPane()
                        case .library: LibraryPane()
                        case .memory: MemoryPane()
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 40)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(DS.Color.surface)
                // Opening the regions brings them into view; they start below the fold.
                .onChange(of: app.isExpanded(ShowMoreList.settingsMaps)) { _, open in
                    guard open else { return }
                    withAnimation(reduced ? nil : DS.Motion.page) {
                        proxy.scrollTo(ShowMoreList.settingsMaps, anchor: .top)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .frame(width: 720, height: 520)
        .background(TitlebarHider())
        .modifier(HiddenWindowTitle())
        .toolbarBackground(.hidden, for: .windowToolbar)
    }
}

private struct PaneRow: View {
    let pane: SettingsPane
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(pane.icon, size: DS.IconSize.m)
                    .frame(width: 18)
                Text(pane.title)
                    .font(DS.Font.ui)
                Spacer()
            }
            .foregroundStyle(DS.Color.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: DS.Layout.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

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

private struct PaneFooter: View {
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

private struct ModelsPane: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var prefs: PreferencesStore
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        let recommended = CatalogStore.recommendedModel(forMemoryGB: SystemMemory.totalGB, catalog: app.catalog)
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                ForEach(app.catalog.models) { model in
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

private struct LibraryPane: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var prefs: PreferencesStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var library: LibraryService
    @EnvironmentObject private var updater: AppUpdater
    @Environment(\.motionReduced) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wikipediaSection

            SettingsGroup {
                ForEach(app.catalog.library.filter { $0.source == "kiwix" && !$0.isWikipedia }) { item in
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
                    Text("Add a ZIM file…")
                }
            }
            .buttonStyle(GhostButtonStyle())
            .padding(.top, 8)

            MapsSettingsGroup()

            SettingsGroup {
                SettingsRow(
                    title: "Update Library automatically",
                    subtitle: "Get new editions in the background when you're online."
                ) {
                    Toggle("Update Library automatically", isOn: $prefs.prefs.autoUpdateLibrary)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }
                if updater.isAvailable {
                    SettingsRow(
                        title: "Check for updates automatically",
                        subtitle: "Look for a new version of Almanac once a day."
                    ) {
                        Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }
                }
            }
            .padding(.top, 18)

            PaneFooter(text: "\(Format.bytes(SystemMemory.freeDiskBytes)) free on this Mac.")
        }
    }

    /// Wikipedias on this Mac or on their way, and the suggested language; the other
    /// languages behind "Other languages".
    @ViewBuilder private var wikipediaSection: some View {
        let all = ContentSuggestion.wikipedias(in: app.catalog)
        let suggested = app.suggestedWikipedia?.id
        let shown = all.filter { $0.id == suggested || installed($0) != nil || activeGroup($0) != nil }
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

    /// Open archives that aren't in the catalog, e.g. ZIMs the user added.
    private var otherItems: [(id: String, title: String, path: URL)] {
        library.openItems.filter { open in
            !app.catalog.library.contains { item in installed(item)?.id == open.id }
        }
    }

    private func installed(_ item: CatalogLibraryItem) -> (id: String, title: String, path: URL)? {
        item.variants.lazy.compactMap { library.item(kiwixName: $0.kiwixName, flavour: $0.flavour) }.first
    }

    private func activeGroup(_ item: CatalogLibraryItem) -> DownloadGroup? {
        downloads.groups.first { $0.id == item.id || $0.id.hasPrefix(item.id + ":") }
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
        let group = activeGroup(item)
        if let group, group.isUnfinished {
            SettingsRow(title: title(item), subtitle: group.statusText, progress: group.barFraction) {
                DownloadRowControls(group: group)
            }
        } else if let group, group.state == .failed {
            SettingsRow(
                title: title(item), subtitle: group.error ?? "The download didn't finish.", subtitleTone: DS.Color.danger
            ) {
                HStack(spacing: 6) {
                    Button("Retry") { app.retryDownload(group.id) }
                        .buttonStyle(SecondaryButtonStyle())
                    DownloadCancelButton(ids: [group.id])
                }
            }
        } else if let open = installed(item) {
            SettingsRow(title: title(item), subtitle: subtitle(for: item, open: open)) {
                if item.required {
                    Text("On this Mac")
                        .font(DS.Font.ui)
                        .foregroundStyle(DS.Color.textTertiary)
                        .padding(.horizontal, 10)
                } else {
                    removeMenu(id: open.id)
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

    private func removeMenu(id: String) -> some View {
        Menu {
            Button("Remove from This Mac", role: .destructive) { library.close(id: id, deleteFile: true) }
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
        .accessibilityLabel("More for \(library.displayName(archiveID: id))")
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

// MARK: - Memory

private struct MemoryPane: View {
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
        let text = newFact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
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

private struct HiddenWindowTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// Hides the Settings window's title text and separator; the pane title is drawn in the content.
private struct TitlebarHider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.styleMask.insert(.fullSizeContentView)
            // ⌘, should open Settings at once, without the window zoom.
            window.animationBehavior = .none
        }
    }
}
