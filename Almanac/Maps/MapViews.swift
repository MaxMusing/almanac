import AppKit
import SwiftUI
import WebKit

/// The Map page's content: the map, or how to get one (`MapEmptyState`).
struct MapScreen: View {
    @ObservedObject var map: MapController
    @EnvironmentObject private var maps: MapLibrary
    @Environment(\.colorScheme) private var scheme
    @Environment(\.motionReduced) private var reduced

    /// Room the place card takes at the bottom left, kept clear of the search panel's rows.
    private static let cardReserve: CGFloat = 270

    var body: some View {
        if maps.hasPacks {
            // Full-bleed: the map runs up under the clear toolbar; the panels stay below it.
            ZStack {
                DS.Color.surfaceSecondary
                    .ignoresSafeArea(.container, edges: .top)
                MapWebView(map: map)
                    .accessibilityLabel("Map")
                    .opacity(map.ready ? 1 : 0)
                    .animation(DS.Motion.reveal, value: map.ready)
                    .ignoresSafeArea(.container, edges: .top)
            }
            .overlay(alignment: .topLeading) {
                GeometryReader { geo in
                    let room = geo.size.height - 28 - MapSearchCard.fieldHeight - (map.selection != nil ? Self.cardReserve : 0)
                    MapSearchCard(map: map, maxListHeight: max(MapSearchCard.rowHeight * 2, room))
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
            .tourAnchor("map")
        } else {
            MapEmptyState()
        }
    }
}

private struct MapWebView: NSViewRepresentable {
    let map: MapController
    func makeNSView(context: Context) -> WKWebView { map.webView }
    func updateNSView(_ webView: WKWebView, context: Context) {}
}

/// The selected place: what and where it is, how far from where it was searched, its Library
/// article, a question about it, and its nearby categories.
private struct PlaceCard: View {
    @ObservedObject var map: MapController
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var chat: ChatController
    let selection: MapSelection
    @State private var copied = false
    @State private var copyReset: Task<Void, Never>?

    var body: some View {
        let c = selection.coordinate
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                MapIconBadge(icon: icon.icon, tint: icon.tint, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(selection.name)
                        .font(DS.Font.headline)
                        .foregroundStyle(DS.Color.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textSecondary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                IconButton(icon: .x, help: "Close", size: 24, iconSize: DS.IconSize.s) {
                    map.clearSelection()
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(MapCoordinates.display(lat: c.lat, lon: c.lon))
                        .font(DS.Font.caption.monospacedDigit())
                        .foregroundStyle(DS.Color.textTertiary)
                        .textSelection(.enabled)
                    IconButton(
                        icon: copied ? .check : .copy, help: "Copy coordinates", size: 22, iconSize: DS.IconSize.xs,
                        tint: DS.Color.textTertiary
                    ) { copy(lat: c.lat, lon: c.lon) }
                }
                if let note = distanceNote {
                    Text(note)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                }
            }
            HStack(spacing: 8) {
                if let article = map.selectionArticle {
                    Button("Library article") {
                        chat.show(.library)
                        browser.openArticle(article)
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 30))
                }
                Button("Ask about this place") { ask() }
                    .buttonStyle(SecondaryButtonStyle(height: 30))
            }
            let nearby = Array(map.shortcuts.prefix(6))
            if !nearby.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Nearby")
                        .font(DS.Font.captionMedium)
                        .foregroundStyle(DS.Color.textTertiary)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 8) {
                        ForEach(nearby) { category in
                            Button {
                                map.showNearby(category, around: MapAnchor(lon: c.lon, lat: c.lat, name: selection.name))
                            } label: {
                                MapIconBadge(icon: category.icon, tint: category.tint, size: 30)
                            }
                            .buttonStyle(PressableButtonStyle(scale: DS.Motion.iconPressScale))
                            .help("\(category.title) nearby")
                            .accessibilityLabel("\(category.title) near \(selection.name)")
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .modifier(FloatingPanel())
        .onDisappear { copyReset?.cancel() }
        .tourAnchor("map-place")
    }

    private var icon: (icon: Icon.Name, tint: String?) {
        switch selection {
        case .place(let p): MapPlaceIcon.badge(for: .place(p))
        case .article(let a): MapPlaceIcon.badge(for: .article(a))
        }
    }

    private var subtitle: String {
        switch selection {
        case .place(let p): p.subtitle
        case .article(let a): LibraryService.shared.displayName(archiveID: a.archiveID)
        }
    }

    private var distanceNote: String? {
        guard let anchor = map.selectionAnchor else { return nil }
        switch selection {
        case .place(let p): return anchor.distanceNote(to: p)
        case .article(let a): return anchor.distanceNote(to: MapPlace(name: a.title, kind: "article", lon: a.lon, lat: a.lat, rank: 0))
        }
    }

    private func copy(lat: Double, lon: Double) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MapCoordinates.copyable(lat: lat, lon: lon), forType: .string)
        copied = true
        copyReset?.cancel()
        copyReset = Task {
            do { try await ActiveClock.sleep(1.5) } catch { return }
            copied = false
        }
    }

    /// A new chat with the question ready to send (and the place's article along, when it has
    /// one), as "Ask about it" does for articles.
    private func ask() {
        chat.newChat()
        if let article = map.selectionArticle { chat.attach(article) }
        chat.draft = MapQuestion.text(for: selection)
        chat.composerFocusToken += 1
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

/// Catalog map packs with their state, for Settings › Maps.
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

/// A map pack in Settings › Maps: Get, progress, Retry, or Remove.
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

/// The map's card on the Library home; it opens the Map page.
struct MapCollectionCard: View {
    @EnvironmentObject private var chat: ChatController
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
                Button(maps.hasPacks ? "Open" : "Get maps") { chat.show(.map) }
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
        .onTapGesture { chat.show(.map) }
        .pointerHover($hovering)
        .tourAnchor("library-map-card")
    }
}
