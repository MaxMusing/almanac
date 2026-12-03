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

