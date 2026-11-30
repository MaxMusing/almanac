import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var app: AppState
    var initialStep: Int = 1
    private var step: Int {
        get { app.onboardingStep }
        nonmutating set { app.onboardingStep = newValue }
    }
    @State private var selectedModelID: String
    @State private var showOtherModels = false
    @State private var wikipediaChoice = "text"
    @State private var useTestWikipedia = true  // overnight default: small ZIM
    @State private var selectedExtras: Set<String> = []

    private var memory: Int { SystemMemory.totalGB }
    private var freeBytes: Int64 { SystemMemory.freeDiskBytes }

    init(initialStep: Int = 1) {
        self.initialStep = initialStep
        let rec = CatalogStore.recommendedModel(
            forMemoryGB: SystemMemory.totalGB, catalog: CatalogStore.bundled())
        _selectedModelID = State(initialValue: rec.id)
    }

    var body: some View {
        ZStack {
            AlmanacBackground()
            VStack(spacing: 0) {
                Text("Almanac")
                    .font(.system(size: 40, weight: .semibold, design: .serif))
                    .padding(.top, 36)
                Text("Ask anything, no internet needed.")
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .padding(.bottom, 28)

                Group {
                    if step == 1 { modelStep }
                    else { libraryStep }
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 24)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))

                Spacer(minLength: 20)
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: step)
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("1 · Your model")
                .font(.title2.weight(.semibold))
            Text("This Mac has \(memory) GB memory")
                .foregroundStyle(.secondary)
                .font(.subheadline)

            let primary = CatalogStore.recommendedModel(forMemoryGB: memory, catalog: app.catalog)

            modelRow(primary, badge: "Recommended")

            DisclosureGroup("Other models", isExpanded: $showOtherModels) {
                ForEach(app.catalog.models.filter { $0.id != primary.id }) { m in
                    modelRow(m, badge: nil)
                }
            }
            .padding(.top, 4)

            Button("Continue") { step = 2 }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 8)
        }
        .padding(22)
        .background(cardBackground)
    }

    private func modelRow(_ m: CatalogModel, badge: String?) -> some View {
        Button {
            selectedModelID = m.id
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(m.name)
                            .foregroundStyle(.primary)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                    }
                    Text(byteString(m.bytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selectedModelID == m.id ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selectedModelID == m.id ? Color.accentColor : .secondary)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selectedModelID == m.id ? Color.primary.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var libraryStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("2 · Your Library")
                .font(.title2.weight(.semibold))
            Text("Wikipedia, pick one · \(byteString(freeBytes)) free")
                .foregroundStyle(.secondary)
                .font(.subheadline)

            if let wiki = app.catalog.library.first(where: { $0.id == "wikipedia" }) {
                // Small Wikipedia 100 build for testing (never the 50–127 GB dumps)
                if let test = wiki.testVariant {
                    optionRow(
                        title: test.label ?? "Wikipedia 100 (for testing)",
                        meta: byteString(test.bytes),
                        selected: useTestWikipedia
                    ) {
                        useTestWikipedia = true
                    }
                }
                if let text = wiki.chooseOne?["text"] {
                    optionRow(
                        title: text.label ?? "Text only",
                        meta: sizeLabel(text.bytes),
                        selected: !useTestWikipedia && wikipediaChoice == "text"
                    ) {
                        useTestWikipedia = false
                        wikipediaChoice = "text"
                    }
                }
                if let images = wiki.chooseOne?["images"] {
                    optionRow(
                        title: images.label ?? "With images",
                        meta: sizeLabel(images.bytes),
                        selected: !useTestWikipedia && wikipediaChoice == "images"
                    ) {
                        useTestWikipedia = false
                        wikipediaChoice = "images"
                    }
                }
            }

            Text("Add if you like")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 4)

            ForEach(app.catalog.library.filter { !$0.required }) { item in
                optionRow(
                    title: item.name,
                    meta: byteString(item.bytes ?? 0),
                    selected: selectedExtras.contains(item.id)
                ) {
                    if selectedExtras.contains(item.id) { selectedExtras.remove(item.id) }
                    else { selectedExtras.insert(item.id) }
                }
            }

            Text("Downloads keep going while you chat")
                .font(.caption)
                .foregroundStyle(.tertiary)

            HStack {
                Button("Back") { step = 1 }
                    .buttonStyle(.bordered)
                Spacer()
                Button("Start chatting") {
                    guard let model = app.catalog.models.first(where: { $0.id == selectedModelID })
                    else { return }
                    let extras = app.catalog.library.filter { selectedExtras.contains($0.id) }
                    app.completeOnboarding(
                        model: model,
                        wikipediaChoice: wikipediaChoice,
                        extras: extras,
                        useTestWikipedia: useTestWikipedia
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(.top, 8)
        }
        .padding(22)
        .background(cardBackground)
    }

    private func optionRow(title: String, meta: String, selected: Bool, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(meta).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? Color.primary.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.primary.opacity(0.03))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }

    private func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func sizeLabel(_ bytes: Int64) -> String {
        let need = bytes - freeBytes
        if need > 0 {
            return "\(byteString(bytes)) · needs \(byteString(need)) more space"
        }
        return byteString(bytes)
    }
}
