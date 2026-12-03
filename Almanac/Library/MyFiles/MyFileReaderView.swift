import AppKit
import PDFKit
import SwiftUI

/// One of the user's own files, opened at a citation: a PDF in PDFKit at the cited page, or
/// anything else as plain text with the cited passage marked. No web view ever shows a user's
/// file, so nothing in it runs or loads.
struct MyFileReaderView: View {
    /// `<fileID>#p<page>` or `<fileID>#s<section>` (see `MyFilePath`).
    let path: String
    var snippet: String?
    @ObservedObject private var myFiles = MyFiles.shared

    var body: some View {
        if let target = MyFilePath(path), let file = myFiles.file(id: target.fileID) {
            if file.kind == .pdf {
                MyPDFView(url: myFiles.url(for: file), page: target.page ?? 1, snippet: snippet)
                    .id(path)
            } else if file.status == .indexing {
                message("Almanac is still reading this file.")
            } else {
                MyFileTextView(fileID: file.id, section: Self.section(target)).id(path)
            }
        } else {
            message("This file is no longer in My files.")
        }
    }

    private static func section(_ target: MyFilePath) -> Int {
        if case .section(let section) = target.anchor { return section }
        return 0
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(DS.Font.callout)
            .foregroundStyle(DS.Color.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A file's text around the cited passage, which is marked and scrolled to.
private struct MyFileTextView: View {
    let fileID: String
    let section: Int
    @State private var chunks: [MyFileChunk] = []

    /// Passages shown before and after the cited one.
    static let before = 200
    static let after = 400

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(chunks, id: \.ordinal) { chunk in
                        Text(chunk.text.replacingOccurrences(of: "\n", with: "\n\n"))
                            .font(DS.Font.body)
                            .lineSpacing(DS.Font.bodyLineSpacing)
                            .foregroundStyle(DS.Color.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
                                    .fill(chunk.ordinal == section ? DS.Color.highlight : .clear)
                            )
                            .id(chunk.ordinal)
                    }
                }
                .frame(maxWidth: DS.Layout.column, alignment: .leading)
                .padding(.horizontal, DS.Layout.gutter)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .task(id: "\(fileID)#\(section)") {
                let (store, id) = (MyFiles.shared.store, fileID)
                let range = max(0, section - Self.before)...(section + Self.after)
                let found = await Task.detached(priority: .userInitiated) { (try? store.chunks(fileID: id, ordinals: range)) ?? [] }.value
                chunks = found
                await Task.yield()
                proxy.scrollTo(section, anchor: .top)
            }
        }
    }
}

/// PDFKit's view at the cited page, with the cited words highlighted when they can be found.
/// Links open only http, https and mailto, in the browser.
private struct MyPDFView: NSViewRepresentable {
    let url: URL
    let page: Int
    var snippet: String?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = NSColor(DS.Color.surface)
        view.delegate = context.coordinator
        guard let document = PDFDocument(url: url), document.pageCount > 0 else { return view }
        view.document = document
        guard let target = document.page(at: min(max(page - 1, 0), document.pageCount - 1)) else { return view }
        view.go(to: target)
        // Again once the view has its size, or it stays at the top.
        Task { @MainActor in view.go(to: target) }
        if let words = Self.searchable(snippet),
            let found = document.findString(words, withOptions: [.caseInsensitive]).first(where: { $0.pages.contains(target) })
        {
            found.color = NSColor(DS.Color.highlight)
            view.highlightedSelections = [found]
        }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}

    /// The start of the cited sentence, short enough to sit on one line of the page.
    static func searchable(_ snippet: String?) -> String? {
        let words = (snippet ?? "").split(whereSeparator: \.isWhitespace).prefix(6)
        guard words.count >= 3 else { return nil }
        return words.joined(separator: " ")
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency PDFViewDelegate {
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            guard MarkdownInline.isAllowedLink(url) else { return }
            NSWorkspace.shared.open(url)
        }
    }
}
