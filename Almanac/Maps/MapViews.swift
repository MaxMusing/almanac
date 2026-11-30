import SwiftUI
import WebKit

/// The Library's Map screen.
struct MapScreen: View {
    @ObservedObject var map: MapController
    @EnvironmentObject private var maps: MapLibrary
    @Environment(\.colorScheme) private var scheme
    @Environment(\.motionReduced) private var reduced

    var body: some View {
        if maps.hasPacks {
            ZStack {
                DS.Color.surfaceSecondary
                MapWebView(map: map)
                    .accessibilityLabel("Map")
                    .opacity(map.ready ? 1 : 0)
                    .animation(DS.Motion.reveal, value: map.ready)
            }
            .overlay(alignment: .topLeading) {
                if !map.results.isEmpty {
                    MapResultsPanel(map: map)
                        .padding(14)
                        .transition(.nudge(y: -6, reduced: reduced))
                } else if !map.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    noMatches
                        .padding(14)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let selection = map.selection {
                    PlaceCard(map: map, selection: selection)
                        .padding(16)
                        .transition(.nudge(y: 8, reduced: reduced))
                        .id(selection.name)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                MapZoomControls(map: map)
                    .padding(.trailing, 16)
                    .padding(.bottom, 34)
            }
            .animation(DS.Motion.enter, value: map.selection)
            .onAppear { map.appear(dark: scheme == .dark) }
            .onChange(of: scheme) { map.setTheme(dark: scheme == .dark) }
            .tourAnchor("library-map")
        } else {
            MapEmptyState()
        }
    }

    private var noMatches: some View {
        Text(maps.places.indexing ? "Indexing places…" : "No places match “\(map.query)”")
            .font(DS.Font.ui)
            .foregroundStyle(DS.Color.textSecondary)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).fill(DS.Color.composer))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Color.border, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
    }
}

private struct MapWebView: NSViewRepresentable {
    let map: MapController
    func makeNSView(context: Context) -> WKWebView { map.webView }
    func updateNSView(_ webView: WKWebView, context: Context) {}
}

/// A floating panel, styled like the composer, for map overlays.
private struct FloatingPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: DS.Radius.card + 2, style: .continuous).fill(DS.Color.composer))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card + 2, style: .continuous)
                    .strokeBorder(DS.Color.border, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
    }
}

private struct MapResultsPanel: View {
    @ObservedObject var map: MapController

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(map.results.enumerated()), id: \.element.id) { i, result in
                Button {
                    map.chooseResult(result)
                } label: {
                    row(result)
                }
                .buttonStyle(RowButtonStyle(selected: map.resultIndex == i))
                .accessibilityAddTraits(map.resultIndex == i ? .isSelected : [])
            }
        }
        .padding(6)
        .frame(width: 320)
        .modifier(FloatingPanel())
    }

    private func row(_ result: MapSearchResult) -> some View {
        let (icon, title, subtitle): (Icon.Name, String, String) =
            switch result {
            case .place(let p): (.pin, p.name, p.kindLabel)
            case .article(let a): (.fileText, a.title, LibraryService.shared.displayName(archiveID: a.archiveID))
            }
        return HStack(spacing: 10) {
            Icon(icon, size: DS.IconSize.s)
                .foregroundStyle(DS.Color.textTertiary)
                .frame(width: 18)
            Text(title)
                .font(DS.Font.ui)
                .foregroundStyle(DS.Color.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(subtitle)
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.textTertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .contentShape(Rectangle())
    }
}

private struct PlaceCard: View {
    @ObservedObject var map: MapController
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var chat: ChatController
    let selection: MapSelection

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selection.name)
                        .font(DS.Font.headline)
                        .foregroundStyle(DS.Color.textPrimary)
                        .lineLimit(2)
                    Text(subtitle)
                        .font(DS.Font.caption.monospacedDigit())
                        .foregroundStyle(DS.Color.textTertiary)
                }
                Spacer(minLength: 0)
                IconButton(icon: .x, help: "Close", size: 24, iconSize: DS.IconSize.s) {
                    map.clearSelection()
                }
            }
            if let article = map.selectionArticle {
                HStack(spacing: 8) {
                    Button("Read article") { browser.openArticle(article) }
                        .buttonStyle(PrimaryButtonStyle(height: 30))
                    Button("Ask about it") { chat.askAbout(article) }
                        .buttonStyle(SecondaryButtonStyle(height: 30))
                }
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .modifier(FloatingPanel())
        .tourAnchor("map-place")
    }

    private var subtitle: String {
        let c = selection.coordinate
        let coords = String(format: "%.4f°%@, %.4f°%@", abs(c.lat), c.lat >= 0 ? "N" : "S", abs(c.lon), c.lon >= 0 ? "E" : "W")
        switch selection {
        case .place(let p): return "\(p.kindLabel) · \(coords)"
        case .article(let a): return "\(LibraryService.shared.displayName(archiveID: a.archiveID)) · \(coords)"
        }
    }
}

private struct MapZoomControls: View {
    @ObservedObject var map: MapController

    var body: some View {
        VStack(spacing: 0) {
            IconButton(icon: .plus, help: "Zoom in", size: 32) { map.zoom(by: 1) }
            Rectangle().fill(DS.Color.borderLight).frame(width: 20, height: 1)
            IconButton(icon: .minus, help: "Zoom out", size: 32) { map.zoom(by: -1) }
        }
        .padding(2)
        .modifier(FloatingPanel())
    }
}

// MARK: - Getting maps

/// Catalog map packs with their state, shared by the Map screen and Settings.
@MainActor
struct MapPackStatus {
    let item: CatalogLibraryItem
    let installed: MapPack?
    let group: DownloadGroup?

    var isDownloading: Bool { group?.isUnfinished == true }
    var failed: Bool { group?.state == .failed }

    var detail: String {
        if let group, isDownloading { return group.statusText }
        if let installed { return "On this Mac · \(Format.bytes(installed.bytes))" }
        return [MapRegions.detail(of: item), item.bytes.map(Format.bytes)].compactMap { $0 }.joined(separator: " · ")
    }

    /// On this Mac, on its way, or stopped: always listed.
    var isPresent: Bool { installed != nil || group != nil }

    static func all(app: AppState, maps: MapLibrary, downloads: DownloadManager) -> [MapPackStatus] {
        app.catalog.library.filter { $0.source == "pmtiles" }.map { item in
            MapPackStatus(item: item, installed: maps.pack(for: item), group: downloads.group(item.id))
        }
    }
}

private struct MapEmptyState: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Maps")
                        .font(DS.Font.display)
                        .foregroundStyle(DS.Color.textPrimary)
                    Text("Download a map once and pan, zoom and search places without the internet.")
                        .font(DS.Font.callout)
                        .foregroundStyle(DS.Color.textSecondary)
                }
                MapPackList(list: ShowMoreList.mapScreen)
                Text("Map data © OpenStreetMap contributors, from Protomaps.")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, DS.Space.xxxl)
            .padding(.top, 40)
            .frame(maxWidth: .infinity)
        }
    }
}

/// A map pack in Settings or on the Map screen: Get, progress, Retry, or Remove.
struct MapPackRow: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var maps: MapLibrary
    let status: MapPackStatus
    var suggested = false

    var body: some View {
        SettingsRow(
            title: status.item.name, badge: suggested && status.installed == nil ? "Suggested" : nil,
            subtitle: status.failed ? (status.group?.error ?? "The download didn't finish.") : status.detail,
            subtitleTone: status.failed ? DS.Color.danger : DS.Color.textSecondary,
            progress: status.isDownloading ? status.group?.barFraction : nil
        ) {
            if status.isDownloading, let group = status.group {
                DownloadRowControls(group: group)
            } else if status.failed, let group = status.group {
                Button("Retry") { app.retryDownload(group.id) }
                    .buttonStyle(SecondaryButtonStyle())
            } else if let installed = status.installed {
                Menu {
                    Button("Remove from This Mac", role: .destructive) { maps.remove(installed.id) }
                } label: {
                    Icon(.dotsThree)
                        .foregroundStyle(DS.Color.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
                .accessibilityLabel("More for \(status.item.name)")
            } else {
                Button("Get") { app.getLibraryItem(status.item) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}

/// The Maps group in Settings → Library.
struct MapsSettingsGroup: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Maps")
                .padding(.leading, 4)
                .id(ShowMoreList.settingsMaps)
            MapPackList(list: ShowMoreList.settingsMaps)
        }
        .padding(.top, 18)
    }
}

/// Map packs on this Mac or on their way, the world map and the suggested region; every
/// other region behind "More regions", searchable and grouped by continent.
struct MapPackList: View {
    /// Names this list's "More regions" state, so the UI tour can open it.
    let list: String
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var maps: MapLibrary
    @EnvironmentObject private var downloads: DownloadManager
    @Environment(\.motionReduced) private var reduced
    @State private var query = ""

    var body: some View {
        let all = MapPackStatus.all(app: app, maps: maps, downloads: downloads)
        let world = ContentSuggestion.worldMap(in: app.catalog)?.id
        let suggested = ContentSuggestion.mapRegion(in: app.catalog)
        let shown = all.filter { $0.isPresent || $0.item.id == world || $0.item.id == suggested?.id }
            .sorted { a, b in a.item.id == world || (b.item.id != world && a.item.id == suggested?.id) }
        let others = all.filter { !shown.map(\.item.id).contains($0.item.id) }
        let open = app.isExpanded(list)

        VStack(alignment: .leading, spacing: 8) {
            SettingsGroup {
                ForEach(shown, id: \.item.id) { status in
                    MapPackRow(status: status, suggested: status.item.id == suggested?.id && status.item.id != world)
                }
            }
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    FilterField(prompt: "Search countries and regions", text: $query)
                    let groups = MapRegions.grouped(
                        others.map(\.item), matching: query, firstContinent: suggested?.map?.region?.continent)
                    let byID = Dictionary(others.map { ($0.item.id, $0) }, uniquingKeysWith: { a, _ in a })
                    ForEach(groups) { group in
                        SectionHeader(title: group.continent)
                            .padding(.leading, 4)
                            .padding(.top, 6)
                        SettingsGroup {
                            ForEach(group.items.compactMap { byID[$0.id] }, id: \.item.id) { MapPackRow(status: $0) }
                        }
                    }
                    if groups.isEmpty {
                        Text("No regions match “\(query)”")
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.Color.textTertiary)
                            .padding(.leading, 4)
                    }
                }
                .transition(.nudge(y: -DS.Motion.nudge, reduced: reduced))
            }
            if !others.isEmpty {
                DisclosureButton(title: "More regions", expanded: open) { app.toggleExpanded(list) }
            }
        }
    }
}

/// The map's card on the Library home.
struct MapCollectionCard: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var maps: MapLibrary
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                CollectionIcon(data: nil, fallback: .map)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Map")
                        .font(DS.Font.headline)
                        .foregroundStyle(DS.Color.textPrimary)
                    Text(maps.hasPacks ? Format.bytes(maps.packs.reduce(0) { $0 + $1.bytes }) : "Not downloaded")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                }
            }
            Text(maps.hasPacks ? maps.drawOrder.map(\.name).joined(separator: " · ") : "Offline maps from OpenStreetMap, with places from your Library.")
                .font(DS.Font.ui)
                .foregroundStyle(DS.Color.textSecondary)
                .lineLimit(2, reservesSpace: true)
            HStack {
                Text(maps.places.count > 0 ? "\(maps.places.count.formatted()) places" : "")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
                Spacer(minLength: 0)
                Button(maps.hasPacks ? "Open" : "Get maps") { browser.open(.map) }
                    .buttonStyle(SecondaryButtonStyle(height: 26))
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .fill(hovering ? DS.Color.hover : DS.Color.surfaceSecondary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Color.borderLight, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .onTapGesture { browser.open(.map) }
        .pointerHover($hovering)
        .tourAnchor("library-map-card")
    }
}
