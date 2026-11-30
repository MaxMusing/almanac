import SwiftUI
import WebKit

struct ReaderPanel: View {
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var library: LibraryService
    @Environment(\.almanacScreenshotting) private var screenshotting

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.readerCitation?.title ?? "Library")
                        .font(.headline)
                        .lineLimit(2)
                    Text("Wikipedia · offline")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    chat.readerVisible = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
            }
            .padding(14)

            Divider()

            if let c = chat.readerCitation,
                let content = library.readHTML(archiveID: c.archiveID, path: c.path)
            {
                ZimWebView(
                    html: content.html, mime: content.mime, basePath: c.path, archiveID: c.archiveID)
            } else if let c = chat.readerCitation, screenshotting {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(c.title).font(.title3.weight(.semibold))
                        Text(
                            c.snippet
                                ?? "Chlorine is commonly used to disinfect drinking water. Typical household bleach guidance for clear water is a few drops per litre, with contact time before drinking."
                        )
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(14)
                }
            } else {
                VStack(spacing: 12) {
                    Text("Open a citation chip to read the article.")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    if !screenshotting {
                        TextField("Search Library", text: browseBinding)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(runBrowse)
                    }
                    List(browseHits, id: \.id) { hit in
                        Button(hit.title) {
                            chat.openCitation(
                                Citation(
                                    id: UUID().uuidString, index: 1, title: hit.title,
                                    path: hit.path, archiveID: hit.archiveID, snippet: hit.snippet))
                        }
                    }
                }
                .padding(14)
            }

            Divider()
            Button("Ask about this article") {
                chat.askAboutArticle()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(14)
            .disabled(chat.readerCitation == nil)
        }
        .background(Color.primary.opacity(0.015))
    }

    @State private var browseQuery = ""
    @State private var browseHits: [LibrarySearchHit] = []

    private var browseBinding: Binding<String> {
        Binding(get: { browseQuery }, set: { browseQuery = $0 })
    }

    private func runBrowse() {
        browseHits = library.searchAttributed(browseQuery, limit: 20)
    }
}

struct ZimWebView: NSViewRepresentable {
    let html: Data
    let mime: String
    let basePath: String
    let archiveID: String

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        return wv
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let css = """
        <style>
        body { font-family: -apple-system, BlinkMacSystemFont, 'New York', serif;
               padding: 12px 16px; line-height: 1.55; color: CanvasText; background: transparent;
               max-width: 100%; }
        img { max-width: 100%; height: auto; }
        a { color: #b85c38; }
        mark, .searchmatch { background: rgba(255, 214, 10, 0.35); }
        </style>
        """
        var page = String(data: html, encoding: .utf8) ?? ""
        if page.lowercased().contains("<head>") {
            page = page.replacingOccurrences(of: "<head>", with: "<head>" + css, options: .caseInsensitive)
        } else {
            page = css + page
        }
        webView.loadHTMLString(page, baseURL: URL(string: "zim://\(archiveID)/"))
    }
}
