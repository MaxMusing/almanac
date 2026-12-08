import SwiftUI

// MARK: - Icons and tints

/// Badge colours for map categories, the same as the map's own badges and pins (`categories`
/// in style.js), so a pharmacy reads the same in the list and on the map.
enum MapTint {
    private static let medical = DS.Color.dynamic(light: 0xD2483F, dark: 0xE0605A)
    private static let safety = DS.Color.dynamic(light: 0x3B6CB4, dark: 0x5585CC)
    private static let water = DS.Color.dynamic(light: 0x2F8CC0, dark: 0x3F9BD0)
    private static let food = DS.Color.dynamic(light: 0x3D8A58, dark: 0x4C9A67)
    private static let transit = DS.Color.dynamic(light: 0x5D6B7B, dark: 0x76869A)
    private static let landmark = DS.Color.dynamic(light: 0x8A6A9C, dark: 0x9B7CAE)

    /// The colour for a `PlaceCategory.tint`; nil for anything else, drawn neutral.
    static func color(_ key: String?) -> Color? {
        switch key {
        case "medical": medical
        case "safety": safety
        case "water": water
        case "food": food
        case "transit": transit
        case "landmark": landmark
        default: nil
        }
    }
}

extension PlaceCategory {
    var icon: Icon.Name {
        switch id {
        case "hospital": .crossCase
        case "clinic": .stethoscope
        case "pharmacy": .pills
        case "fuel": .fuelpump
        case "water": .drop
        case "toilets": .toilet
        case "shelter": .home
        case "groceries": .cart
        case "food": .forkKnife
        case "emergency": .shield
        case "lodging": .bed
        default: .mappin
        }
    }
}

/// The icon and badge colour family of a place in results and on its card.
enum MapPlaceIcon {
    static func icon(for place: MapPlace) -> Icon.Name {
        if let category = place.category.flatMap(PlaceCategory.with(id:)) { return category.icon }
        switch place.group {
        case .street: return .road
        case .water: return .waves
        case .poi: return .mappin
        case .place:
            switch place.kind {
            case "country": return .globe
            case "region": return .map
            case "locality", "macrohood", "neighbourhood": return .buildings
            default: return .mappin
            }
        }
    }

    static func tint(for place: MapPlace) -> String? {
        place.category.flatMap(PlaceCategory.with(id:))?.tint
    }

    static func badge(for result: MapSearchResult) -> (icon: Icon.Name, tint: String?) {
        switch result {
        case .place(let p): (icon(for: p), tint(for: p))
        case .article: (.fileText, nil)
        case .category(let c): (c.icon, c.tint)
        }
    }
}

/// A round icon: white on the category's colour, or quiet on a neutral fill.
struct MapIconBadge: View {
    let icon: Icon.Name
    var tint: String?
    var size: CGFloat = 26

    var body: some View {
        let color = MapTint.color(tint)
        Icon(icon, size: (size * 0.5).rounded(), weight: size < 30 ? .bold : .regular)
            .foregroundStyle(color == nil ? DS.Color.textSecondary : .white)
            .frame(width: size, height: size)
            .background(Circle().fill(color ?? DS.Color.hover))
    }
}

// MARK: - The search card

/// The Map page's search, floating at the top left like Maps: a field, and under it what fits
/// the moment: category shortcuts and recent searches while the field is empty, results while
/// typing, or a category's nearest places. ⌘F puts the caret here (`MapController.focusSearch`),
/// ↑ and ↓ walk the rows, Return picks one and Escape clears, then leaves the field.
struct MapSearchCard: View {
    @ObservedObject var map: MapController
    /// How tall the rows under the field may get before they scroll.
    let maxListHeight: CGFloat
    @EnvironmentObject private var maps: MapLibrary
    @FocusState private var focused: Bool
    @State private var text = ""

    static let width: CGFloat = 340
    static let fieldHeight: CGFloat = 40
    static let rowHeight: CGFloat = 44
    static let headerHeight: CGFloat = 28
    static let gridCellHeight: CGFloat = 78

    var body: some View {
        let panel = map.panel
        VStack(spacing: 0) {
            field
            if panel != .none {
                Hairline()
                ScrollViewReader { proxy in
                    ScrollView {
                        content(panel)
                            .padding(6)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(contentHeight(panel) + 12, maxListHeight))
                    .onChange(of: map.resultIndex) {
                        if let id = rowID(at: map.resultIndex, panel: panel) { proxy.scrollTo(id) }
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(width: Self.width)
        .modifier(FloatingPanel())
        // Between kinds of panel, not on every keystroke: rows snap, like a native list.
        .animation(DS.Motion.reveal, value: panel)
        .onChange(of: text) { if text != map.query { map.search(text) } }
        .onChange(of: map.query) { if text != map.query { text = map.query } }
        .onChange(of: map.searchFocusToken) { focused = true }
        .onChange(of: focused) { map.searchFocused = focused }
        .onAppear {
            text = map.query
            map.searchFocused = focused
        }
        .tourAnchor("map-search-card")
    }

    private var field: some View {
        HStack(spacing: 8) {
            Icon(.magnifyingGlass, size: DS.IconSize.m)
                .foregroundStyle(DS.Color.textTertiary)
            TextField("Search places", text: $text)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .font(DS.Font.callout)
                .focused($focused)
                .onSubmit { choose(nil) }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onExitCommand {
                    if !text.isEmpty || map.nearby != nil {
                        map.clearSearch()
                        text = ""
                    } else {
                        focused = false
                    }
                }
                .accessibilityLabel("Search places")
            if !text.isEmpty || map.nearby != nil {
                IconButton(icon: .xCircle, help: "Clear search", size: 24, iconSize: DS.IconSize.s, tint: DS.Color.textTertiary) {
                    map.clearSearch()
                    text = ""
                    focused = true
                }
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, 8)
        .frame(height: Self.fieldHeight)
        .tourAnchor("map-search")
    }

    // MARK: Content

    @ViewBuilder private func content(_ panel: MapSearchPanel) -> some View {
        switch panel {
        case .none: EmptyView()
        case .suggestions: suggestions
        case .results: results
        case .nearby: nearby
        }
    }

    /// Fixed row heights, so the card is as tall as its rows and only scrolls past `maxListHeight`.
    private func contentHeight(_ panel: MapSearchPanel) -> CGFloat {
        switch panel {
        case .none:
            return 0
        case .suggestions:
            let shortcuts = map.shortcuts.count
            let grid = shortcuts == 0 ? 0 : Self.headerHeight + CGFloat((shortcuts + 3) / 4) * Self.gridCellHeight
            let recents = map.recentResults.isEmpty ? 0 : Self.headerHeight + CGFloat(map.recentResults.count) * Self.rowHeight
            return grid + recents
        case .results:
            if map.sections.isEmpty { return Self.rowHeight }
            let headers = map.sections.count > 1 ? CGFloat(map.sections.count) * Self.headerHeight : 0
            let rows = CGFloat(MapResultSection.rows(map.sections).count) * Self.rowHeight
            return headers + rows + (maps.places.indexing ? Self.headerHeight : 0)
        case .nearby:
            let places = map.nearby?.places.count ?? 0
            return Self.rowHeight + max(1, CGFloat(places)) * Self.rowHeight
        }
    }

    private var suggestions: some View {
        let shortcuts = map.shortcuts
        let recents = map.recentResults
        return VStack(alignment: .leading, spacing: 0) {
            if !shortcuts.isEmpty {
                header("Find nearby")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 0) {
                    ForEach(Array(shortcuts.enumerated()), id: \.element.id) { i, category in
                        shortcut(category, highlighted: focused && map.resultIndex == i)
                    }
                }
            }
            if !recents.isEmpty {
                HStack {
                    Text("Recents")
                        .font(DS.Font.captionMedium)
                        .foregroundStyle(DS.Color.textTertiary)
                    Spacer()
                    Button("Clear") { map.clearRecents() }
                        .buttonStyle(.plain)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textSecondary)
                        .accessibilityLabel("Clear recent searches")
                }
                .padding(.horizontal, 8)
                .frame(height: Self.headerHeight)
                ForEach(Array(recents.enumerated()), id: \.element.id) { i, result in
                    row(result, distance: nil, index: shortcuts.count + i)
                        .id("r:" + result.id)
                }
            }
        }
    }

    private func shortcut(_ category: PlaceCategory, highlighted: Bool) -> some View {
        Button {
            choose(.category(category))
        } label: {
            VStack(spacing: 5) {
                MapIconBadge(icon: category.icon, tint: category.tint, size: 34)
                Text(category.title)
                    .font(DS.Font.footnote)
                    .foregroundStyle(DS.Color.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.gridCellHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(selected: highlighted))
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .id(MapSearchResult.category(category).id)
    }

    @ViewBuilder private var results: some View {
        let sections = map.sections
        if sections.isEmpty {
            // Nothing yet for what's typed: say why once the search has answered.
            if map.resultsQuery == map.query {
                message(maps.places.indexing && maps.places.count == 0 ? indexingText : "No places match “\(map.query)”")
            } else {
                Color.clear.frame(height: Self.rowHeight)
            }
        } else {
            let starts = sections.indices.map { i in sections[..<i].reduce(0) { $0 + $1.rows.count } }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { s, section in
                    if sections.count > 1 { header(section.title) }
                    ForEach(Array(section.rows.enumerated()), id: \.element.id) { i, result in
                        row(result, distance: distance(result, from: map.searchAnchor), index: starts[s] + i)
                            .id(result.id)
                    }
                }
                if maps.places.indexing {
                    Text(indexingText)
                        .font(DS.Font.caption.monospacedDigit())
                        .foregroundStyle(DS.Color.textTertiary)
                        .padding(.horizontal, 8)
                        .frame(height: Self.headerHeight)
                }
            }
        }
    }

    @ViewBuilder private var nearby: some View {
        if let nearby = map.nearby {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(nearby.category.title)
                        .font(DS.Font.uiMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                    Text(nearby.subtitle)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: Self.rowHeight, alignment: .leading)
                .accessibilityElement(children: .combine)
                if !nearby.loaded {
                    message("Finding \(nearby.category.title.lowercased())…")
                } else if nearby.places.isEmpty {
                    message("No \(nearby.category.title.lowercased()) within \(Int(MapNearby.maxKm)) km")
                } else {
                    ForEach(Array(nearby.places.enumerated()), id: \.element.id) { i, place in
                        row(.place(place), distance: nearby.anchor.meters(to: place), index: i)
                            .id("p:" + place.id)
                            .onHover { inside in
                                if inside {
                                    map.hover(place)
                                } else if map.hoveredID == place.id {
                                    map.hover(nil)
                                }
                            }
                    }
                }
            }
        }
    }

    // MARK: Rows

    private func row(_ result: MapSearchResult, distance meters: Double?, index: Int) -> some View {
        let (icon, tint) = MapPlaceIcon.badge(for: result)
        let (title, subtitle) = Self.text(for: result)
        let distance = meters.map { Format.distance($0) }
        // The row the keys are on while typing, or the place whose card is open.
        let highlighted = (focused && map.resultIndex == index) || Self.isSelected(result, map.selection)
        return Button {
            choose(result)
        } label: {
            HStack(spacing: 10) {
                MapIconBadge(icon: icon, tint: tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(DS.Font.ui)
                        .foregroundStyle(DS.Color.textPrimary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.Color.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let distance {
                    Text(distance)
                        .font(DS.Font.caption.monospacedDigit())
                        .foregroundStyle(DS.Color.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(selected: highlighted))
        .accessibilityLabel([title, subtitle, distance.map { "\($0) away" }].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    static func isSelected(_ result: MapSearchResult, _ selection: MapSelection?) -> Bool {
        switch (result, selection) {
        case (.place(let p), .place(let s)?): p.id == s.id
        case (.article(let a), .article(let s)?): a.id == s.id
        default: false
        }
    }

    static func text(for result: MapSearchResult) -> (title: String, subtitle: String?) {
        switch result {
        case .place(let p): (p.name, p.subtitle)
        case .article(let a): (a.title, LibraryService.shared.displayName(archiveID: a.archiveID))
        case .category(let c): (c.title, "Nearest first")
        }
    }

    private func distance(_ result: MapSearchResult, from anchor: MapAnchor?) -> Double? {
        guard let anchor else { return nil }
        switch result {
        case .place(let p): return anchor.meters(to: p)
        case .article(let a): return anchor.meters(to: a)
        case .category: return nil
        }
    }

    /// The scroll id of the row at `index`: recent searches are apart from the shortcuts, which
    /// can name the same category.
    private func rowID(at index: Int, panel: MapSearchPanel) -> String? {
        let rows = map.rows
        guard rows.indices.contains(index) else { return nil }
        return panel == .suggestions && index >= map.shortcuts.count ? "r:" + rows[index].id : rows[index].id
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(DS.Font.captionMedium)
            .foregroundStyle(DS.Color.textTertiary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: Self.headerHeight, maxHeight: Self.headerHeight, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(DS.Font.ui)
            .foregroundStyle(DS.Color.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
    }

    private var indexingText: String {
        "Getting places ready to search… \(Int((maps.places.progress * 100).rounded()))%"
    }

    // MARK: Keys

    private func move(_ delta: Int) -> KeyPress.Result {
        guard !map.rows.isEmpty else { return .ignored }
        map.moveResult(delta)
        return .handled
    }

    /// A place or article leaves the field, so the suggestions don't open over the map it flies
    /// to; a category keeps it, to walk its list.
    private func choose(_ result: MapSearchResult?) {
        let rows = map.rows
        guard let picked = result ?? (rows.indices.contains(map.resultIndex) ? rows[map.resultIndex] : nil) else { return }
        map.chooseResult(picked)
        if case .category = picked { return }
        if map.nearby == nil { text = "" }
        focused = false
    }
}

/// A floating panel over the map: translucent like Maps' cards, with a hairline edge and a
/// soft shadow, in light and dark.
struct FloatingPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.thickMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card + 2, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card + 2, style: .continuous)
                    .strokeBorder(DS.Color.border, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.12), radius: 14, y: 4)
    }
}
