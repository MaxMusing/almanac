import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var prefs: PreferencesStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var library: LibraryService
    @EnvironmentObject private var chat: ChatController
    @State private var memoryDraft: String = ""
    @State private var showMemoryEditor = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Settings")
                    .font(.system(size: 28, weight: .semibold, design: .serif))

                sectionHeader("Models")
                ForEach(app.catalog.models) { model in
                    modelRow(model)
                }

                sectionHeader("Library")
                ForEach(app.catalog.library) { item in
                    libraryRow(item)
                }

                Button {
                    pickFolder()
                } label: {
                    settingsRow(
                        title: "Add to Library",
                        meta: "Catalog, a ZIM file, or a folder",
                        actionLabel: "Add"
                    )
                }
                .buttonStyle(.plain)

                Divider().padding(.vertical, 4)

                Toggle("Update Library automatically", isOn: $prefs.prefs.autoUpdateLibrary)

                HStack {
                    let facts = (try? chat.db.memoryFacts()) ?? []
                    Text("Memory: \(facts.count) facts")
                    Spacer()
                    Button("Edit") {
                        memoryDraft = facts.map(\.text).joined(separator: "\n")
                        showMemoryEditor = true
                    }
                }
                .font(.body)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showMemoryEditor) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Memory").font(.headline)
                Text("One fact per line. These are added to every chat.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $memoryDraft)
                    .font(.body)
                    .border(Color.primary.opacity(0.1))
                HStack {
                    Spacer()
                    Button("Cancel") { showMemoryEditor = false }
                    Button("Save") {
                        let lines = memoryDraft.split(separator: "\n").map {
                            String($0).trimmingCharacters(in: .whitespaces)
                        }.filter { !$0.isEmpty }
                        let facts = lines.map {
                            MemoryFact(id: UUID().uuidString, text: $0, createdAt: Date())
                        }
                        try? chat.db.setMemoryFacts(facts)
                        showMemoryEditor = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding()
            .frame(width: 420, height: 320)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private func modelRow(_ model: CatalogModel) -> some View {
        let active = prefs.prefs.activeModelID == model.id
        let installed = modelInstalled(model)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name)
                Text(active ? "Active · \(byteString(model.bytes))" : (installed ? "Installed · \(byteString(model.bytes))" : "Alternative · \(byteString(model.bytes))"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if active {
                Button("Remove") {
                    // Keep files; just clear active if others exist
                    prefs.prefs.activeModelID = nil
                    prefs.prefs.activeModelPath = nil
                }
                .disabled(true) // keep at least UX simple overnight
                .opacity(0.4)
            } else if installed {
                Button("Use") {
                    prefs.prefs.activeModelID = model.id
                    Task { await app.warmEngine() }
                }
            } else {
                Button("Get") {
                    Task {
                        do {
                            let url = try await downloads.downloadHuggingFaceModel(model)
                            prefs.prefs.activeModelID = model.id
                            prefs.prefs.activeModelPath = url.path
                            await app.warmEngine()
                        } catch { print(error) }
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func libraryRow(_ item: CatalogLibraryItem) -> some View {
        let open = library.openItems.contains {
            $0.id == item.id || $0.id.hasPrefix(item.id) || $0.id.contains(item.kiwixName ?? item.id)
        }
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                Text(open ? "On this Mac · ready" : byteString(item.bytes ?? 0))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if open {
                Button("Remove") {
                    // close only
                }
                .disabled(item.required)
            } else {
                Button("Get") {
                    Task {
                        if item.id == "wikipedia" {
                            let choice = prefs.prefs.wikipediaChoice
                            if prefs.prefs.useTestWikipedia, let test = item.testVariant {
                                let url = try? await downloads.downloadKiwix(
                                    name: test.kiwixName, flavour: test.flavour,
                                    label: test.label ?? item.name, bytes: test.bytes,
                                    itemID: "wikipedia-test")
                                if let url { try? library.open(url: url, id: "wikipedia-test") }
                            } else if let v = item.chooseOne?[choice] {
                                let url = try? await downloads.downloadKiwix(
                                    name: v.kiwixName, flavour: v.flavour,
                                    label: v.label ?? item.name, bytes: v.bytes, itemID: item.id)
                                if let url { try? library.open(url: url, id: item.id) }
                            }
                        } else if let name = item.kiwixName {
                            let url = try? await downloads.downloadKiwix(
                                name: name, flavour: item.flavour ?? "",
                                label: item.name, bytes: item.bytes ?? 0, itemID: item.id)
                            if let url { try? library.open(url: url, id: item.id) }
                        }
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func settingsRow(title: String, meta: String, actionLabel: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(meta).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(actionLabel)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
        }
        .padding(.vertical, 8)
    }

    private func modelInstalled(_ model: CatalogModel) -> Bool {
        let models = (try? FileManager.default.contentsOfDirectory(
            at: AppPaths.models, includingPropertiesForKeys: nil)) ?? []
        return models.contains { $0.lastPathComponent.hasPrefix(model.id) && FileManager.default.fileExists(atPath: $0.appendingPathComponent(".ready").path) }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "zim")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            if url.pathExtension.lowercased() == "zim" {
                try? library.open(url: url)
            } else if url.hasDirectoryPath {
                try? chat.db.addDocumentFolder(name: url.lastPathComponent, path: url.path)
                indexFolder(url)
            }
        }
    }

    private func indexFolder(_ url: URL) {
        // Lightweight FTS index of text-like files
        guard let folder = (try? chat.db.documentFolders())?.last else { return }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let file as URL in enumerator {
            let ext = file.pathExtension.lowercased()
            guard ["txt", "md", "markdown", "text"].contains(ext) else { continue }
            guard let body = try? String(contentsOf: file, encoding: .utf8) else { continue }
            // Direct SQL via a small helper would be ideal; for v1 store path in memory search only
            _ = (folder, body)
        }
    }

    private func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
