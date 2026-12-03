import SwiftUI

/// Documents dropped or pasted in the chat go to My files (photos still go with the message). The
/// composer shows a quiet chip for each, and the question sent next tells the model to look in them
/// first.
enum ComposerFiles {
    /// Documents My files can read, by their extension, and the rest.
    static func split(_ documents: [URL]) -> (readable: [URL], unreadable: [URL]) {
        var readable: [URL] = []
        var unreadable: [URL] = []
        for url in documents {
            if MyFileKind.extensions[url.pathExtension.lowercased()] != nil {
                readable.append(url)
            } else {
                unreadable.append(url)
            }
        }
        return (readable, unreadable)
    }

    /// The composer's files after an add: those added, and those that were already there.
    static func added(_ outcomes: [MyFiles.AddOutcome], to ids: [String]) -> [String] {
        var ids = ids
        for outcome in outcomes {
            switch outcome {
            case .added(let id), .duplicate(let id):
                if !ids.contains(id) { ids.append(id) }
            case .refused:
                break
            }
        }
        return ids
    }

    /// One calm line about the files that weren't added, or nil when all were.
    static func notice(unreadable: [URL], outcomes: [MyFiles.AddOutcome]) -> String? {
        var lines = unreadable.map { MyFileRefusal.unsupported.message(name: $0.lastPathComponent) }
        var allUnsupported = true
        for case .refused(let name, let refusal) in outcomes {
            lines.append(refusal.message(name: name))
            if refusal != .unsupported { allUnsupported = false }
        }
        guard lines.count > 1 else { return lines.first }
        return allUnsupported
            ? "Almanac can’t read these \(lines.count) files. It reads PDFs, Word documents, text, Markdown, RTF, web pages and EPUB books."
            : "\(lines.count) files weren’t added to My files."
    }

    /// The chip's line: "Added to My files: Lease.pdf".
    static func title(_ file: MyFile) -> String {
        "Added to My files: \(file.originalName)"
    }

    /// The chip's quiet second part while the file is read, or why reading failed; nil once it's ready.
    static func detail(_ file: MyFile, progress: MyFileProgress?) -> String? {
        file.status == .ready ? nil : file.detail(progress: progress)
    }

    /// The line added to the question for the model, naming the files the way search shows them.
    static func hint(_ files: [MyFile]) -> String? {
        let usable = files.filter { $0.status != .failed }
        guard !usable.isEmpty else { return nil }
        let names = usable.map { "“\($0.title)”" }.joined(separator: ", ")
        let one = usable.count == 1
        var hint = "(The user just added \(one ? "this file" : "these files") to My files: \(names). Search and read \(one ? "it" : "them") first.)"
        if usable.contains(where: { $0.status == .indexing }) {
            hint += " (Almanac is still reading \(one ? "it" : "some of them"), so search may not find everything yet.)"
        }
        return hint
    }
}

/// Files just added to My files from the chat, above the composer's text. Removing one only stops
/// the next question from pointing at it; the file stays in My files.
struct ComposerFilesBar: View {
    @ObservedObject var composer: ComposerModel
    @ObservedObject private var myFiles = MyFiles.shared

    var body: some View {
        let files = composer.files.compactMap { myFiles.file(id: $0) }
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(files) { file in
                    chip(file)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .padding(.horizontal, 14)
            .padding(.bottom, -6)
        }
    }

    private func chip(_ file: MyFile) -> some View {
        let detail = ComposerFiles.detail(file, progress: myFiles.progress[file.id])
        return HStack(spacing: 7) {
            HStack(spacing: 7) {
                Icon(.fileText, size: DS.IconSize.s)
                    .foregroundStyle(DS.Color.textTertiary)
                Text(ComposerFiles.title(file))
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Button {
                DS.Motion.snap { composer.files.removeAll { $0 == file.id } }
            } label: {
                Icon(.x, size: 9, weight: .bold)
                    .foregroundStyle(DS.Color.textTertiary)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(PressableButtonStyle(scale: DS.Motion.iconPressScale))
            .help("Leave out of this question. It stays in My files.")
            .accessibilityLabel("Leave \(file.title) out of this question")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 26)
        .background(Capsule(style: .continuous).fill(DS.Color.surfaceSecondary))
        .overlay(Capsule(style: .continuous).strokeBorder(DS.Color.borderLight, lineWidth: 1))
    }
}
