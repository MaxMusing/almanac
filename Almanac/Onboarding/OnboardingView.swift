import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var app: AppState
    @State private var selectedModelID: String = ""
    @State private var showOtherModels = false
    @State private var wikipediaKey = "test"
    @State private var selectedExtras: Set<String> = []
    @Environment(\.motionReduced) private var reduced

    private var memory: Int { SystemMemory.totalGB }
    private var freeBytes: Int64 { SystemMemory.freeDiskBytes }
    private var step: Int { app.onboardingStep }

    var body: some View {
        ZStack {
            DS.Color.surface.ignoresSafeArea()
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        Spacer(minLength: 40)
                        AlmanacMark(size: 48)
                            .padding(.bottom, 20)
                        StepPills(current: step, total: 2)
                            .padding(.bottom, 18)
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
            }
        }
        .toolbar(.hidden, for: .windowToolbar)
        .onAppear(perform: preselect)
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
        let others = app.catalog.models.filter { $0.id != primary.id }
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
            Button {
                DS.Motion.perform(DS.Motion.disclose) { showOtherModels.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(showOtherModels ? "Fewer options" : "Other models")
                    Icon(.caretDown, size: DS.IconSize.xs, weight: .bold)
                        .rotationEffect(.degrees(showOtherModels ? 180 : 0))
                        .animation(DS.Motion.inOut(DS.Motion.Duration.disclose), value: showOtherModels)
                }
            }
            .buttonStyle(GhostButtonStyle())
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
                        Text(modelBlurb(m))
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

    private func modelBlurb(_ m: CatalogModel) -> String {
        switch m.recommendedFor.min() ?? 16 {
        case ..<20: "Fast, and good for everyday questions."
        case ..<30: "Smarter answers. Best with 24 GB or more."
        default: "The most capable. Best with 32 GB or more."
        }
    }

    // MARK: Step 2

    private var libraryStep: some View {
        let wiki = app.catalog.library.first { $0.id == "wikipedia" }
        return VStack(spacing: 0) {
            title(
                "Build your Library",
                subtitle: "Almanac answers from what you download here and shows its sources. You can add more later.")

            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Wikipedia · choose one")
                    .padding(.leading, 4)
                if let wiki {
                    ForEach(wikipediaOptions(wiki), id: \.key) { option in
                        OptionCard(selected: wikipediaKey == option.key, style: .radio) {
                            wikipediaKey = option.key
                        } content: {
                            optionText(
                                title: option.title, detail: option.detail,
                                meta: sizeLabel(
                                    option.variant.bytes, kiwixName: option.variant.kiwixName,
                                    flavour: option.variant.flavour))
                        }
                    }
                }

                SectionHeader(title: "Add if you like")
                    .padding(.leading, 4)
                    .padding(.top, 14)
                let extras = app.catalog.library.filter {
                    !$0.required && ($0.bytes ?? 0) > 0 && $0.onboarding != false
                }
                VStack(spacing: 0) {
                    ForEach(Array(extras.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Hairline().padding(.leading, 48) }
                        CheckRow(selected: selectedExtras.contains(item.id)) {
                            if selectedExtras.contains(item.id) {
                                selectedExtras.remove(item.id)
                            } else {
                                selectedExtras.insert(item.id)
                            }
                        } content: {
                            optionText(
                                title: item.name, detail: item.description,
                                meta: sizeLabel(
                                    item.bytes ?? 0, kiwixName: item.kiwixName ?? "", flavour: item.flavour ?? ""))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .strokeBorder(DS.Color.border, lineWidth: 1))
            }

            HStack(spacing: 6) {
                Icon(.hardDrive, size: DS.IconSize.s)
                Text("\(Format.bytes(freeBytes)) free on this Mac · Downloads continue while you chat")
            }
            .font(DS.Font.caption)
            .foregroundStyle(DS.Color.textTertiary)
            .padding(.top, 16)

            HStack(spacing: 10) {
                Button("Back") { go(to: 1) }
                    .buttonStyle(GhostButtonStyle(height: 44))
                    .tourAnchor("onboarding-back")
                Button("Start chatting", action: finish)
                    .buttonStyle(PrimaryButtonStyle(height: 44, fullWidth: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 22)
        }
    }

    private struct WikipediaOption {
        var key: String
        var title: String
        var detail: String
        var variant: CatalogZimVariant
    }

    private func wikipediaOptions(_ wiki: CatalogLibraryItem) -> [WikipediaOption] {
        var out: [WikipediaOption] = []
        if let test = wiki.testVariant {
            out.append(
                .init(key: "test", title: "Top 100 articles", detail: "A small sample to try Almanac with.", variant: test))
        }
        if let text = wiki.chooseOne?["text"] {
            out.append(
                .init(key: "text", title: "Text only", detail: "All of English Wikipedia, without pictures.", variant: text))
        }
        if let images = wiki.chooseOne?["images"] {
            out.append(
                .init(key: "images", title: "With images", detail: "Everything, including photos and diagrams.", variant: images))
        }
        return out
    }

    private func optionText(title: String, detail: String?, meta: (text: String, warn: Bool)) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(DS.Font.calloutMedium)
                    .foregroundStyle(DS.Color.textPrimary)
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

    private func sizeLabel(_ bytes: Int64, kiwixName: String, flavour: String) -> (text: String, warn: Bool) {
        if !kiwixName.isEmpty, DownloadManager.existingZim(named: kiwixName, flavour: flavour) != nil {
            return ("On this Mac", false)
        }
        let need = bytes - freeBytes
        if need > 0 { return ("\(Format.bytes(bytes))\nneeds \(Format.bytes(need)) more", true) }
        return (Format.bytes(bytes), false)
    }

    private func preselect() {
        if UITour.isActive && TourScript.expandOtherModels { showOtherModels = true }
        guard selectedModelID.isEmpty else { return }
        let recommended = CatalogStore.recommendedModel(forMemoryGB: memory, catalog: app.catalog)
        selectedModelID = installedModel?.id ?? recommended.id
    }

    private func finish() {
        guard let model = app.catalog.models.first(where: { $0.id == selectedModelID }), ModelFit(model).fits else { return }
        let wiki = app.catalog.library.first { $0.id == "wikipedia" }
        let variant = wiki.flatMap { w in wikipediaOptions(w).first { $0.key == wikipediaKey }?.variant }
        let extras = app.catalog.library.filter { selectedExtras.contains($0.id) }
        app.prefs.prefs.wikipediaChoice = wikipediaKey
        DS.Motion.perform(DS.Motion.enter) {
            app.completeOnboarding(model: model, wikipedia: variant, extras: extras)
        }
    }
}

/// A checkbox row inside a grouped card, for optional extras.
struct CheckRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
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
                .frame(width: 18, height: 18)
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

    @ViewBuilder private var indicator: some View {
        switch style {
        case .radio:
            Circle()
                .strokeBorder(selected ? DS.Color.ink : DS.Color.borderHeavy, lineWidth: selected ? 5 : 1.5)
                .frame(width: 18, height: 18)
        case .checkbox:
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
            .frame(width: 18, height: 18)
        }
    }
}
