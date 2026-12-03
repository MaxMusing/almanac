import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var app: AppState
    @State private var selectedModelID: String = ""
    @State private var showOtherModels = false
    @State private var wikipediaKey = "test"
    @State private var languageCode = ""
    @State private var selectedExtras: Set<String> = []
    @State private var selectedMaps: Set<String> = []
    @State private var mapQuery = ""
    @Environment(\.motionReduced) private var reduced

    private var memory: Int { SystemMemory.totalGB }
    private var freeBytes: Int64 { SystemMemory.freeDiskBytes }
    private var step: Int { app.onboardingStep }

    var body: some View {
        ZStack {
            DS.Color.surface.ignoresSafeArea()
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            Spacer(minLength: 40)
                            AlmanacMark(size: 48)
                                .padding(.bottom, 20)
                            StepPills(current: step, total: 2)
                                .padding(.bottom, 18)
                            OnboardingDriveCard(drives: app.drives)
                            Group {
                                if step == 1 { modelStep } else { libraryStep }
                            }
                            .id(step)
                            .transition(stepTransition)
                            Spacer(minLength: 40)
                        }
                        .frame(maxWidth: 480)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                        .padding(.horizontal, 32)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // Opening the regions brings them into view; they start below the fold.
                    .onChange(of: app.isExpanded(ShowMoreList.onboardingMaps)) { _, open in
                        guard open else { return }
                        withAnimation(reduced ? nil : DS.Motion.page) {
                            proxy.scrollTo(ShowMoreList.onboardingMaps, anchor: .top)
                        }
                    }
                }
            }
        }
        .toolbar(.hidden, for: .windowToolbar)
        .onAppear(perform: preselect)
        .onAppear { app.drives.start() }
    }

    /// The old step leaves fast so the two never sit on top of each other; the new one blends
    /// in from the side it comes from (forward from the right, back from the left).
    private var stepTransition: AnyTransition {
        .asymmetric(
            insertion: .morph.combined(with: .offset(x: reduced ? 0 : step == 1 ? -12 : 12)),
            removal: AnyTransition.morph.animation(DS.Motion.out(0.12)))
    }

    private func go(to newStep: Int) {
        DS.Motion.perform(DS.Motion.page) { app.onboardingStep = newStep }
    }

    // MARK: Step 1

    private var modelStep: some View {
        let recommended = CatalogStore.recommendedModel(forMemoryGB: memory, catalog: app.catalog)
        let installed = installedModel
        let primary = installed ?? recommended
        let choices = CatalogStore.modelChoices(forMemoryGB: memory, catalog: app.catalog) { app.installedDirectory(for: $0) != nil }
        let others = choices.filter { $0.id != primary.id }
        return VStack(spacing: 0) {
            title(
                "Choose your model",
                subtitle: installed != nil
                    ? "Almanac runs entirely on this Mac, so nothing you ask leaves it. You already have this one."
                    : "Almanac runs entirely on this Mac, so nothing you ask leaves it. This one suits \(memory) GB of memory.")

            VStack(spacing: 8) {
                modelCard(primary, recommended: primary.id == recommended.id)
                if showOtherModels {
                    ForEach(others) { m in
                        modelCard(m, recommended: m.id == recommended.id)
                            .transition(.nudge(y: -DS.Motion.nudge, reduced: reduced))
                    }
                }
            }
            DisclosureButton(title: "Other models", expanded: showOtherModels) { showOtherModels.toggle() }
                .tourAnchor("onboarding-more")
                .padding(.top, 10)

            Button("Continue") {
                go(to: 2)
            }
            .buttonStyle(PrimaryButtonStyle(height: 44, fullWidth: true))
            .keyboardShortcut(.defaultAction)
            .tourAnchor("onboarding-continue")
            .padding(.top, 24)

            VStack(spacing: 4) {
                Text("You can switch models any time in Settings.")
                Text(AboutAlmanac.privacyShort)
            }
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.textTertiary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 14)
            .tourAnchor("onboarding-privacy")

            // For a Mac without internet: the open panel, so choosing the drive needs no permission prompt.
            Button("Have an Almanac drive?") { app.pickDriveToInstall(fromOnboarding: true) }
                .buttonStyle(GhostButtonStyle())
                .padding(.top, 6)
        }
    }

    /// A model already on this Mac that this Mac can run.
    private var installedModel: CatalogModel? {
        app.catalog.models.first { app.installedDirectory(for: $0) != nil && ModelFit($0).fits }
    }

    private func modelCard(_ m: CatalogModel, recommended: Bool) -> some View {
        let installed = app.installedDirectory(for: m) != nil
        // Models too big for this Mac's memory are shown but can't be picked.
        let fit = ModelFit(m)
        let alternate = CatalogStore.isAlternate(m, forMemoryGB: memory, catalog: app.catalog)
        return OptionCard(selected: selectedModelID == m.id, style: .radio) {
            if fit.fits { selectedModelID = m.id }
        } content: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(m.name)
                            .font(DS.Font.calloutMedium)
                            .foregroundStyle(fit.fits ? DS.Color.textPrimary : DS.Color.textTertiary)
                        if recommended { Badge(text: "Recommended") }
                    }
                    if fit.fits {
                        Text(alternate ? "Faster answers, a little less capable." : m.blurb ?? "")
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.Color.textSecondary)
                    } else {
                        HStack(spacing: 4) {
                            Icon(.warning, size: DS.IconSize.xs, weight: .fill)
                            Text(fit.message)
                        }
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.warning)
                    }
                }
                Spacer(minLength: 12)
                Text(installed ? "On this Mac" : Format.bytes(m.bytes))
                    .font(DS.Font.caption.monospacedDigit())
                    .foregroundStyle(installed ? DS.Color.success : DS.Color.textTertiary)
            }
        }
        .disabled(!fit.fits)
    }

    // MARK: Step 2

    private var wikipedias: [CatalogLibraryItem] { ContentSuggestion.wikipedias(in: app.catalog) }

    private var selectedWikipedia: CatalogLibraryItem? {
        wikipedias.first { $0.wikipediaLanguage == languageCode } ?? app.suggestedWikipedia
    }

    /// The recommended Library (`RecommendedLibrary`) as one line, with Customize opening the
    /// full pickers on exactly those picks.
    private var libraryStep: some View {
        let recommendation = self.recommendation
        let customizing = app.customizingLibrary || recommendation == nil
        return VStack(spacing: 0) {
            title(
                "Build your Library",
                subtitle: "Almanac answers from what you download here and shows its sources. You can add more later.")

            Group {
                if customizing {
                    libraryPickers
                    customizedTotal
                } else if let recommendation {
                    recommendedSummary(recommendation)
                    HStack(spacing: 6) {
                        Icon(.hardDrive, size: DS.IconSize.s)
                        Text("\(Format.bytes(freeBytes)) free on this Mac · Downloads continue while you chat")
                    }
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
                    .padding(.top, 16)
                }
            }
            .transition(.morph)

            HStack(spacing: 10) {
                Button("Back") { go(to: 1) }
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .tourAnchor("onboarding-back")
                if !customizing, recommendation?.insufficientSpace == true {
                    Button("Customize", action: customize)
                        .buttonStyle(PrimaryButtonStyle(height: 44, fullWidth: true))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(customizing ? "Start chatting" : "Continue", action: finish)
                        .buttonStyle(PrimaryButtonStyle(height: 44, fullWidth: true))
                        .keyboardShortcut(.defaultAction)
                        .tourAnchor("onboarding-finish")
                }
            }
            .padding(.top, 22)
        }
        .onChange(of: app.customizingLibrary) { _, open in
            if open, let recommendation = self.recommendation { apply(recommendation.selection) }
        }
    }

    // MARK: Recommended Library

    private var selectedModel: CatalogModel? { app.catalog.models.first { $0.id == selectedModelID } }

    /// The step-1 model's share of the download: nothing when it's on this Mac.
    private var modelBytes: Int64 {
        guard let model = selectedModel, app.installedDirectory(for: model) == nil else { return 0 }
        return model.bytes
    }

    /// A Wikipedia on this Mac, or the language chosen before, wins over the Mac's languages.
    private var preferredLanguages: [String] {
        let installed = wikipedias.first { item in
            item.variants.contains { DownloadManager.existingZim(named: $0.kiwixName, flavour: $0.flavour) != nil }
        }
        return [installed?.wikipediaLanguage, app.prefs.prefs.libraryLanguage].compactMap { $0 } + Locale.preferredLanguages
    }

    private var recommendation: RecommendedLibrary? {
        guard let model = selectedModel else { return nil }
        return RecommendedLibrary.choose(
            catalog: app.catalog, model: model, modelInstalled: app.installedDirectory(for: model) != nil,
            freeBytes: freeBytes, preferredLanguages: preferredLanguages, timeZone: TimeZone.current.identifier,
            region: Locale.current.region?.identifier
        ) { item, variant in
            app.bytesToDownload(item, variant: variant)
        }
    }

    /// "Almanac will download 38.2 GB · Customize", how long that takes at the speed this Mac has
    /// measured (nothing before it has one), what's in it, and whether Wikipedia fits.
    private func recommendedSummary(_ recommendation: RecommendedLibrary) -> some View {
        VStack(spacing: 6) {
            if recommendation.insufficientSpace {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Icon(.warning, size: DS.IconSize.xs, weight: .fill)
                    Text(recommendation.insufficientNote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.warning)
                Text("Customize to choose a smaller Library.")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textSecondary)
            } else {
                HStack(spacing: 2) {
                    Text(
                        recommendation.totalDownloadBytes > 0
                            ? "Almanac will download \(Format.bytes(recommendation.totalDownloadBytes))"
                            : "Everything is already on this Mac"
                    )
                    .font(DS.Font.calloutMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                    Text("·")
                        .font(DS.Font.callout)
                        .foregroundStyle(DS.Color.textTertiary)
                        .padding(.leading, 4)
                    Button("Customize", action: customize)
                        .buttonStyle(GhostButtonStyle(foreground: DS.Color.textPrimary))
                        .tourAnchor("onboarding-customize")
                }
                if let estimate = DownloadTime.sentence(bytes: recommendation.totalDownloadBytes, at: app.prefs.prefs.downloadSpeed) {
                    Text(estimate)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let contents = recommendation.contents
                if !contents.isEmpty {
                    Hairline()
                        .padding(.vertical, 8)
                    LibraryContentsList(lines: contents)
                }
                if let note = recommendation.wikipediaNote {
                    Text(note)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Color.border, lineWidth: 1))
    }

    /// What the pickers hold, in the recommendation's terms.
    private var pickerSelection: RecommendedLibrary.Selection {
        let wiki = selectedWikipedia
        let installedMaps = Set(MapRegions.packs(in: app.catalog).filter { app.maps.pack(for: $0) != nil }.map(\.id))
        return RecommendedLibrary.Selection(
            language: wiki?.wikipediaLanguage ?? languageCode, wikipediaKey: wiki.flatMap(selectedOption)?.key ?? "none",
            extras: selectedExtras, maps: selectedMaps.subtracting(installedMaps))
    }

    /// The pickers' total, worked out as the recommendation's is, so the two always agree, with
    /// how long it takes once this Mac has a measured speed.
    private var customizedTotal: some View {
        let total = RecommendedLibrary.downloadBytes(of: pickerSelection, catalog: app.catalog, modelBytes: modelBytes) { item, variant in
            app.bytesToDownload(item, variant: variant)
        }
        let tooBig = total > freeBytes
        let time = DownloadTime.estimate(bytes: total, at: app.prefs.prefs.downloadSpeed).map { ", \($0)" } ?? ""
        return HStack(spacing: 6) {
            Icon(tooBig ? .warning : .hardDrive, size: DS.IconSize.s)
            Text(
                total > 0
                    ? "Almanac will download \(Format.bytes(total))\(time) · \(Format.bytes(freeBytes)) free on this Mac"
                    : "Nothing new to download · \(Format.bytes(freeBytes)) free on this Mac"
            )
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Font.caption)
        .foregroundStyle(tooBig ? DS.Color.warning : DS.Color.textTertiary)
        .padding(.top, 16)
    }

    private func customize() {
        if let recommendation { apply(recommendation.selection) }
        DS.Motion.perform(DS.Motion.page) { app.customizingLibrary = true }
    }

    /// Checks exactly these picks in the pickers.
    private func apply(_ selection: RecommendedLibrary.Selection) {
        languageCode = selection.language
        wikipediaKey = selection.wikipediaKey
        selectedExtras = selection.extras
        selectedMaps = selection.maps
    }

    // MARK: Pickers

    private var libraryPickers: some View {
        // Ranked items show even when onboarding doesn't offer them otherwise (the Know-how
        // sources), so a recommended one can be unchecked here.
        let extras = app.catalog.library.filter {
            $0.source == "kiwix" && !$0.isWikipedia && !$0.required && ($0.bytes ?? 0) > 0
                && ($0.onboarding != false || $0.recommended != nil)
        }
        return VStack(alignment: .leading, spacing: 8) {
            languageSection

            SectionHeader(title: "Wikipedia · choose one")
                .padding(.leading, 4)
                .padding(.top, 14)
            if let wiki = selectedWikipedia {
                let key = selectedOption(wiki)?.key
                ForEach(wikipediaOptions(wiki), id: \.key) { option in
                    OptionCard(selected: key == option.key, style: .radio) {
                        wikipediaKey = option.key
                    } content: {
                        optionText(
                            title: option.title, detail: option.detail,
                            meta: option.variant.map { sizeLabel($0.bytes, kiwixName: $0.kiwixName, flavour: $0.flavour) }
                                ?? (text: "", warn: false))
                    }
                }
            }

            mapSection
                .padding(.top, 14)

            if !extras.isEmpty {
                SectionHeader(title: "Add if you like")
                    .padding(.leading, 4)
                    .padding(.top, 14)
                rowGroup(extras) { item in
                    CheckRow(selected: selectedExtras.contains(item.id)) {
                        toggle(item.id, in: &selectedExtras)
                    } content: {
                        optionText(title: item.name, detail: item.description, meta: sizeLabel(item))
                    }
                }
            }
        }
    }

    // MARK: Language

    /// The suggested language (and the chosen one, if different) as cards; the rest behind
    /// "Other languages".
    @ViewBuilder private var languageSection: some View {
        let suggested = app.suggestedWikipedia?.wikipediaLanguage ?? "en"
        let open = app.isExpanded(ShowMoreList.onboardingLanguages)
        // A choice from the open list stays where it was clicked; closing the list keeps it in view.
        let pinned = wikipedias.filter { $0.wikipediaLanguage == suggested || (!open && $0.wikipediaLanguage == languageCode) }
            .sorted { a, _ in a.wikipediaLanguage == suggested }
        let others = wikipedias.filter { item in !pinned.contains { $0.id == item.id } }

        SectionHeader(title: "Language")
            .padding(.leading, 4)
        ForEach(pinned) { item in
            OptionCard(selected: languageCode == item.wikipediaLanguage, style: .radio) {
                chooseLanguage(item)
            } content: {
                languageText(item, suggested: item.wikipediaLanguage == suggested)
            }
        }
        if open {
            rowGroup(others) { item in
                CheckRow(selected: languageCode == item.wikipediaLanguage, radio: true) {
                    chooseLanguage(item)
                } content: {
                    languageText(item, suggested: false)
                }
            }
            .transition(.nudge(y: -DS.Motion.nudge, reduced: reduced))
        }
        if !others.isEmpty {
            DisclosureButton(title: "Other languages", expanded: open) { app.toggleExpanded(ShowMoreList.onboardingLanguages) }
                .frame(maxWidth: .infinity)
        }
    }

    private func languageText(_ item: CatalogLibraryItem, suggested: Bool) -> some View {
        let code = item.wikipediaLanguage
        let english = LanguageName.english(code)
        let native = LanguageName.native(code)
        let variant = selectedOption(item)?.variant
        return optionText(
            title: native, detail: native == english ? nil : english, badge: suggested ? "Suggested" : nil,
            meta: variant.map { sizeLabel($0.bytes, kiwixName: $0.kiwixName, flavour: $0.flavour) } ?? (text: "", warn: false))
    }

    private func chooseLanguage(_ item: CatalogLibraryItem) {
        languageCode = item.wikipediaLanguage
    }

    // MARK: Maps

    /// The world map and the suggested region; every other region behind "More regions".
    @ViewBuilder private var mapSection: some View {
        let packs = MapRegions.packs(in: app.catalog)
        let world = ContentSuggestion.worldMap(in: app.catalog)
        let suggested = ContentSuggestion.mapRegion(in: app.catalog)
        let open = app.isExpanded(ShowMoreList.onboardingMaps)
        let pinnedIDs = Set([world?.id, suggested?.id].compactMap { $0 }).union(open ? [] : selectedMaps)
            .union(packs.filter { app.maps.pack(for: $0) != nil }.map(\.id))
        let pinned = packs.filter { pinnedIDs.contains($0.id) }
            .sorted { a, b in a.id == world?.id || (b.id != world?.id && a.id == suggested?.id) }

        SectionHeader(title: "Maps · add if you like")
            .padding(.leading, 4)
            .id(ShowMoreList.onboardingMaps)
        rowGroup(pinned) { item in
            mapRow(item, suggested: item.id == suggested?.id && item.id != world?.id)
        }
        if open {
            VStack(alignment: .leading, spacing: 8) {
                FilterField(prompt: "Search countries and regions", text: $mapQuery)
                    .padding(.top, 4)
                let groups = MapRegions.grouped(
                    packs.filter { !pinnedIDs.contains($0.id) }, matching: mapQuery,
                    firstContinent: suggested?.map?.region?.continent)
                ForEach(groups) { group in
                    SectionHeader(title: group.continent)
                        .padding(.leading, 4)
                        .padding(.top, 6)
                    rowGroup(group.items) { item in mapRow(item, suggested: false) }
                }
                if groups.isEmpty {
                    Text("No regions match “\(mapQuery)”")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                        .padding(.leading, 4)
                }
            }
            .transition(.nudge(y: -DS.Motion.nudge, reduced: reduced))
        }
        DisclosureButton(title: "More regions", expanded: open) { app.toggleExpanded(ShowMoreList.onboardingMaps) }
            .frame(maxWidth: .infinity)
    }

    private func mapRow(_ item: CatalogLibraryItem, suggested: Bool) -> some View {
        let installed = app.maps.pack(for: item) != nil
        return CheckRow(selected: installed || selectedMaps.contains(item.id)) {
            if !installed { toggle(item.id, in: &selectedMaps) }
        } content: {
            optionText(
                title: item.name, detail: MapRegions.detail(of: item), badge: suggested ? "Suggested" : nil,
                meta: installed ? (text: "On this Mac", warn: false) : sizeLabel(item.bytes, kiwixName: "", flavour: ""))
        }
    }

    // MARK: Rows

    /// Rows in one grouped card, separated by inset hairlines.
    private func rowGroup<Row: View>(_ items: [CatalogLibraryItem], @ViewBuilder row: @escaping (CatalogLibraryItem) -> Row)
        -> some View
    {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Hairline().padding(.leading, 48) }
                row(item)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Color.border, lineWidth: 1))
    }

    private func toggle(_ id: String, in set: inout Set<String>) {
        if set.remove(id) == nil { set.insert(id) }
    }

    private struct WikipediaOption {
        var key: String
        var title: String
        var detail: String
        /// Nil for "Not now".
        var variant: CatalogZimVariant?
    }

    private func wikipediaOptions(_ wiki: CatalogLibraryItem) -> [WikipediaOption] {
        let language = LanguageName.english(wiki.wikipediaLanguage)
        var out: [WikipediaOption] = []
        if let test = wiki.testVariant {
            out.append(
                .init(key: "test", title: "Top 100 articles", detail: "A small sample to try Almanac with.", variant: test))
        }
        if let mini = wiki.chooseOne?["mini"] {
            out.append(
                .init(
                    key: "mini", title: mini.label ?? "Summaries",
                    detail: "The opening of every \(language) article, without pictures.", variant: mini))
        }
        if let text = wiki.chooseOne?["text"] {
            out.append(
                .init(
                    key: "text", title: "Text only", detail: "All of \(language) Wikipedia, without pictures.", variant: text))
        }
        if let images = wiki.chooseOne?["images"] {
            out.append(
                .init(key: "images", title: "With images", detail: "Everything, including photos and diagrams.", variant: images))
        }
        out.append(.init(key: "none", title: "Not now", detail: "You can add Wikipedia later in Settings.", variant: nil))
        return out
    }

    /// The chosen option, or the language's default when it doesn't offer that one (only
    /// English has the small sample).
    private func selectedOption(_ wiki: CatalogLibraryItem) -> WikipediaOption? {
        let options = wikipediaOptions(wiki)
        return options.first { $0.key == wikipediaKey } ?? options.first { $0.key == wiki.default ?? "text" }
            ?? options.first
    }

    private func optionText(title: String, detail: String?, badge: String? = nil, meta: (text: String, warn: Bool))
        -> some View
    {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(DS.Font.calloutMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                    if let badge { Badge(text: badge) }
                }
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Text(meta.text)
                .font(DS.Font.caption.monospacedDigit())
                .foregroundStyle(
                    meta.warn ? DS.Color.warning : (meta.text == "On this Mac" ? DS.Color.success : DS.Color.textTertiary)
                )
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: Helpers

    private func title(_ text: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Text(text)
                .font(DS.Font.title)
                .tracking(-0.3)
                .foregroundStyle(DS.Color.textPrimary)
            Text(subtitle)
                .font(DS.Font.callout)
                .lineSpacing(2)
                .foregroundStyle(DS.Color.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 22)
    }

    private func sizeLabel(_ bytes: Int64?, kiwixName: String, flavour: String) -> (text: String, warn: Bool) {
        if !kiwixName.isEmpty, DownloadManager.existingZim(named: kiwixName, flavour: flavour) != nil {
            return ("On this Mac", false)
        }
        guard let bytes, bytes > 0 else { return ("", false) }
        let need = bytes - freeBytes
        if need > 0 { return ("\(Format.bytes(bytes))\nneeds \(Format.bytes(need)) more", true) }
        return (Format.bytes(bytes), false)
    }

    /// An extra's size, or "On this Mac" when it's here (an earlier, smaller edition counts).
    private func sizeLabel(_ item: CatalogLibraryItem) -> (text: String, warn: Bool) {
        let state = item.installState { AppState.onDisk($0) }
        if !state.needsDownload { return ("On this Mac", false) }
        if case .partial = state { return sizeLabel(state.missingBytes, kiwixName: "", flavour: "") }
        return sizeLabel(item.bytes, kiwixName: "", flavour: "")
    }

    private func preselect() {
        if UITour.isActive && TourScript.expandOtherModels { showOtherModels = true }
        if languageCode.isEmpty {
            let installed = wikipedias.first { item in
                item.variants.contains { DownloadManager.existingZim(named: $0.kiwixName, flavour: $0.flavour) != nil }
            }
            languageCode = (installed ?? app.suggestedWikipedia)?.wikipediaLanguage ?? "en"
        }
        guard selectedModelID.isEmpty else { return }
        let recommended = CatalogStore.recommendedModel(forMemoryGB: memory, catalog: app.catalog)
        selectedModelID = installedModel?.id ?? recommended.id
    }

    /// Downloads the model, then the Library in priority order: the recommendation, or what
    /// the pickers hold after Customize.
    private func finish() {
        guard let model = selectedModel, ModelFit(model).fits else { return }
        let recommended = app.customizingLibrary ? nil : self.recommendation
        let selection = recommended?.selection ?? pickerSelection
        let library = RecommendedLibrary.downloads(
            for: selection, catalog: app.catalog, region: recommended?.region ?? ContentSuggestion.mapRegion(in: app.catalog))
        app.setExpanded([])
        DS.Motion.perform(DS.Motion.enter) {
            app.customizingLibrary = false
            app.completeOnboarding(model: model, language: selection.language, library: library)
        }
    }
}

/// A checkbox (or, with `radio`, a radio button) row inside a grouped card, for long lists.
struct CheckRow<Content: View>: View {
    let selected: Bool
    var radio = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ChoiceIndicator(selected: selected, radio: radio)
                content().frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(hovering ? DS.Color.hover : DS.Color.surface)
            .contentShape(Rectangle())
            .animation(DS.Motion.hover, value: hovering)
            .animation(DS.Motion.out(0.15), value: selected)
        }
        .buttonStyle(.plain)
        .pointerHover($hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The radio button or checkbox at the start of a choice.
struct ChoiceIndicator: View {
    let selected: Bool
    let radio: Bool

    var body: some View {
        Group {
            if radio {
                Circle()
                    .strokeBorder(selected ? DS.Color.ink : DS.Color.borderHeavy, lineWidth: selected ? 5 : 1.5)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Radius.checkbox, style: .continuous)
                        .fill(selected ? DS.Color.ink : .clear)
                    RoundedRectangle(cornerRadius: DS.Radius.checkbox, style: .continuous)
                        .strokeBorder(selected ? DS.Color.ink : DS.Color.borderHeavy, lineWidth: 1.5)
                    if selected {
                        Icon(.check, size: DS.IconSize.xs, weight: .bold)
                            .foregroundStyle(DS.Color.onInk)
                    }
                }
            }
        }
        .frame(width: 18, height: 18)
    }
}

struct StepPills: View {
    let current: Int
    let total: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...total, id: \.self) { i in
                Capsule(style: .continuous)
                    .fill(i == current ? DS.Color.ink : DS.Color.border)
                    .frame(width: i == current ? 22 : 8, height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(current) of \(total)")
    }
}

struct OptionCard<Content: View>: View {
    enum Style { case radio, checkbox }
    let selected: Bool
    var style: Style
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 14) {
                indicator
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .fill(hovering && !selected ? DS.Color.hover : DS.Color.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(selected ? DS.Color.ink : DS.Color.border, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .animation(DS.Motion.hover, value: hovering)
            .animation(DS.Motion.out(0.15), value: selected)
        }
        .buttonStyle(PressableButtonStyle(scale: DS.Motion.cardPressScale))
        .pointerHover($hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var indicator: some View {
        ChoiceIndicator(selected: selected, radio: style == .radio)
    }
}
