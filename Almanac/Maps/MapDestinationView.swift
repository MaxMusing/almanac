import SwiftUI

/// The Map page beside the sidebar: the map full-bleed under a clear toolbar, with its place
/// search in the toolbar. The map's web view lives for the session (`MapController`), so the page
/// opens where it was left.
struct MapDestinationView: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var maps: MapLibrary
    let showsNewChat: Bool

    var body: some View {
        ZStack {
            DS.Color.surface
            MapScreen(map: maps.controller)
        }
        .toolbar { toolbar }
        .navigationTitle("Map")
        .toolbarBackground(.hidden, for: .windowToolbar)
        // As before, a search left open doesn't greet you on the way back.
        .onDisappear { maps.controller.clearSearch() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if showsNewChat {
            ToolbarItem(placement: .navigation) {
                Button {
                    chat.newChat()
                } label: {
                    Image(icon: .notePencil)
                }
                .help("New chat (⌘N)")
                .accessibilityLabel("New chat")
            }
        }
        // The field draws its own capsule; the system's toolbar glass around it would make a box
        // within a box.
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) {
                searchField
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) {
                searchField
            }
        }
    }

    @ViewBuilder private var searchField: some View {
        if maps.hasPacks {
            MapSearchField(map: maps.controller)
        }
    }
}

/// The Map page's toolbar field: typing searches places (and articles pinned on the map), the
/// arrows pick a result and Return goes there. ⌘F puts the caret here (`MapController.focusSearch`).
private struct MapSearchField: View {
    @ObservedObject var map: MapController
    @FocusState private var focused: Bool
    @State private var text = ""

    var body: some View {
        HStack(spacing: 7) {
            Icon(.magnifyingGlass, size: DS.IconSize.s, weight: .regular)
                .foregroundStyle(DS.Color.textTertiary)
            TextField("Search places", text: $text)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .font(DS.Font.ui)
                .focused($focused)
                .onSubmit { map.chooseResult() }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onExitCommand {
                    if !text.isEmpty { text = "" } else { focused = false }
                }
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Icon(.xCircle, size: DS.IconSize.s, weight: .fill)
                        .foregroundStyle(DS.Color.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, text.isEmpty ? 13 : 9)
        .frame(width: 340, height: LibraryNavControls.height)
        .modifier(ToolbarFieldChrome(focused: focused))
        .onChange(of: text) { if text != map.query { map.search(text) } }
        .onChange(of: map.query) { if text != map.query { text = map.query } }
        .onChange(of: map.searchFocusToken) { focused = true }
        .onAppear { text = map.query }
        .tourAnchor("map-search")
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard !map.results.isEmpty else { return .ignored }
        map.moveResult(delta)
        return .handled
    }
}

// MARK: - No maps yet

/// The Map page before any map is on this Mac: one calm line and one button that gets maps for
/// this Mac's area (`MapStarter`), with the download's progress in place. The map takes over as
/// soon as the first pack is in. Every other pack is in Settings › Maps.
struct MapEmptyState: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var maps: MapLibrary
    @EnvironmentObject private var activity: DownloadActivity
    @EnvironmentObject private var preferences: PreferencesStore
    @Environment(\.motionReduced) private var reduced

    private var region: CatalogLibraryItem? { ContentSuggestion.mapRegion(in: app.catalog) }

    private var phase: MapStarter.Phase {
        MapStarter.phase(
            items: activity.items, queued: (preferences.prefs.pendingLibrary ?? []).map(\.id),
            mapIDs: Set(MapRegions.packs(in: app.catalog).map(\.id)), timeLeft: activity.timeLeft)
    }

    var body: some View {
        let packs = MapStarter.packs(in: app.catalog, region: region)
        let current = phase
        VStack(spacing: 0) {
            emblem
                .padding(.bottom, 18)
            Text("Maps work offline once you've downloaded one.")
                .font(DS.Font.callout)
                .foregroundStyle(DS.Color.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 22)
            ZStack {
                Group {
                    switch current {
                    case .start:
                        start(packs)
                    case .queued:
                        note("Your maps are next in line to download.")
                    case .downloading(let summary):
                        DownloadPanel(summary: summary)
                    case .failed(let summary):
                        FailedPanel(summary: summary)
                    }
                }
                .transition(.nudge(y: DS.Motion.nudge, reduced: reduced))
            }
            // Between states, not on every progress tick.
            .animation(DS.Motion.enter, value: current.step)
            if packs != nil {
                Button("Choose other maps") { app.openSettings(.maps) }
                    .buttonStyle(GhostButtonStyle())
                    .padding(.top, 14)
            }
        }
        .frame(maxWidth: 360)
        .padding(.horizontal, DS.Space.xxxl)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tourAnchor("map-empty")
    }

    private var emblem: some View {
        Icon(.map, size: 28)
            .foregroundStyle(DS.Color.textSecondary)
            .frame(width: 64, height: 64)
            .background(RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous).fill(DS.Color.surfaceSecondary))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous).strokeBorder(DS.Color.borderLight, lineWidth: 1)
            )
    }

    /// The button, and what it gets or why it can't.
    @ViewBuilder private func start(_ packs: [CatalogLibraryItem]?) -> some View {
        if let packs {
            let missing = packs.filter { maps.pack(for: $0) == nil }
            let bytes = MapStarter.bytes(of: packs) { maps.pack(for: $0) != nil }
            let space = MapStarter.spaceNote(bytes: bytes, freeBytes: SystemMemory.freeDiskBytes)
            VStack(spacing: 12) {
                Button("Get maps for your area") { get(missing) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(space != nil || missing.isEmpty)
                    .tourAnchor("map-get")
                if let space {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Icon(.warning, size: DS.IconSize.xs, weight: .fill)
                        Text(space)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.warning)
                    .multilineTextAlignment(.center)
                } else {
                    Text(MapStarter.summary(of: missing, bytes: bytes))
                        .font(DS.Font.caption.monospacedDigit())
                        .foregroundStyle(DS.Color.textTertiary)
                        .multilineTextAlignment(.center)
                }
            }
        } else {
            // This Mac's settings don't say where it is: pick from the full list.
            Button("Choose maps") { app.openSettings(.maps) }
                .buttonStyle(PrimaryButtonStyle())
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.textTertiary)
            .multilineTextAlignment(.center)
            .frame(height: 36)
    }

    /// The world map, then the region, one after the other; the map opens on the region even
    /// while only the world map is in.
    private func get(_ missing: [CatalogLibraryItem]) {
        if let region, let start = MapStarter.startView(for: region) {
            maps.controller.show(lon: start.lon, lat: start.lat, zoom: start.zoom)
        }
        app.getLibraryItemsInTurn(missing)
    }
}

/// One progress over the maps on their way, with Pause or Resume and Cancel, as in the sidebar.
private struct DownloadPanel: View {
    @EnvironmentObject private var app: AppState
    let summary: DownloadManager.Summary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(summary.title)
                    .font(DS.Font.uiMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !summary.paused {
                    Text("\(Int(summary.fraction * 100))%")
                        .font(DS.Font.caption.monospacedDigit())
                        .foregroundStyle(DS.Color.textSecondary)
                }
                HStack(spacing: 0) {
                    if summary.paused {
                        IconButton(icon: .play, help: "Resume", size: 24, iconSize: DS.IconSize.xs) {
                            for id in summary.groupIDs { app.resumeDownload(id) }
                        }
                    } else {
                        IconButton(icon: .pause, help: "Pause", size: 24, iconSize: DS.IconSize.xs) {
                            for id in summary.groupIDs { app.pauseDownload(id) }
                        }
                    }
                    DownloadCancelButton(ids: summary.groupIDs, size: 24, iconSize: DS.IconSize.xs)
                }
                .padding(.trailing, -4)
            }
            ThinProgressBar(value: summary.fraction)
            Text(summary.detail)
                .font(DS.Font.footnote.monospacedDigit())
                .foregroundStyle(DS.Color.textTertiary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(width: 340)
        .cardSurface()
    }
}

/// A map pack that stopped: why, and Retry.
private struct FailedPanel: View {
    @EnvironmentObject private var app: AppState
    let summary: DownloadManager.Summary

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Icon(.warningCircle, size: DS.IconSize.xs, weight: .fill)
                Text(summary.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.danger)
            .multilineTextAlignment(.center)
            Button("Retry") {
                for id in summary.groupIDs { app.retryDownload(id) }
            }
            .buttonStyle(SecondaryButtonStyle())
        }
    }
}
