import AppKit
import SwiftUI

// MARK: - Parser

enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case listItem(level: Int, marker: String, text: String)
    case code(language: String, text: String)
    case quote(String)
    case table(header: [String], rows: [[String]])
    case rule
}

/// Small block-level markdown parser for streamed answers. Tolerates unfinished input
/// (an unclosed code fence renders as code until it closes).
enum MarkdownParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var i = 0

        func flushParagraph() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            paragraph = []
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                let fence = String(trimmed.prefix(3))
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                i += 1
                blocks.append(.code(language: language, text: code.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            if let heading = headingMatch(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading.0, text: heading.1))
                i += 1
                continue
            }

            if isRule(trimmed) {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushParagraph()
                let header = tableCells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    guard row.contains("|"), !row.isEmpty else { break }
                    var cells = tableCells(row)
                    if cells.count < header.count {
                        cells += Array(repeating: "", count: header.count - cells.count)
                    }
                    rows.append(Array(cells.prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quote: [String] = []
                while i < lines.count {
                    let q = lines[i].trimmingCharacters(in: .whitespaces)
                    guard q.hasPrefix(">") else { break }
                    quote.append(String(q.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(quote.joined(separator: "\n")))
                continue
            }

            if let item = listItemMatch(line) {
                flushParagraph()
                var text = item.text
                i += 1
                while i < lines.count {
                    let next = lines[i]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty || listItemMatch(next) != nil { break }
                    guard next.hasPrefix("  ") || next.hasPrefix("\t") else { break }
                    text += "\n" + nextTrimmed
                    i += 1
                }
                blocks.append(.listItem(level: item.level, marker: item.marker, text: text))
                continue
            }

            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    private static func headingMatch(_ line: String) -> (Int, String)? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")).trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") || t.hasPrefix("-") else { return false }
        return t.allSatisfy { "|-: ".contains($0) }
    }

    private static func tableCells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func listItemMatch(_ line: String) -> (level: Int, marker: String, text: String)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let width = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.dropFirst(indent.count)
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            return (width / 2, "•", String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        }
        let digits = rest.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let after = rest.dropFirst(digits.count)
        guard let punct = after.first, punct == "." || punct == ")", after.dropFirst().first == " " else {
            return nil
        }
        return (width / 2, "\(digits).", String(after.dropFirst(2)).trimmingCharacters(in: .whitespaces))
    }
}

// MARK: - Inline

enum MarkdownInline {
    static func attributed(_ text: String, baseSize: CGFloat = 15) -> AttributedString {
        var out =
            (try? AttributedString(
                markdown: text,
                options: .init(
                    allowsExtendedAttributes: true,
                    interpretedSyntax: .inlineOnlyPreservingWhitespace,
                    failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(text)

        for run in out.runs {
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
            out[run.range].font = .system(size: baseSize - 1.5, design: .monospaced)
            out[run.range].backgroundColor = DS.Color.hover
        }
        // Model output decides where links point: anything but the web, mail and places on the
        // map stays plain text. A map link is written back in its one exact shape.
        for run in out.runs {
            guard let link = run.link else { continue }
            if let place = MapLink(url: link) {
                out[run.range].link = place.url
            } else if !isAllowedLink(link) {
                out[run.range].link = nil
            }
        }
        styleCitationMarkers(&out, baseSize: baseSize)
        return out
    }

    /// Links in answers open only for http, https and mailto, never `file:`, `ssh:` or app schemes.
    static func isAllowedLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https" || scheme == "mailto"
    }

    /// What an answer's link may be: the web and mail (`isAllowedLink`), or a place on the map
    /// in exactly `MapLink`'s shape, which opens in Almanac and nowhere else.
    static func isAllowedAnswerLink(_ url: URL) -> Bool {
        isAllowedLink(url) || MapLink(url: url) != nil
    }

    private static let citationPattern = try! NSRegularExpression(pattern: #" ?\[(\d{1,2})\]"#)

    /// Turns "[1]" into a small, quiet superscript marker.
    private static func styleCitationMarkers(_ s: inout AttributedString, baseSize: CGFloat) {
        let plain = String(s.characters)
        guard plain.contains("[") else { return }
        let pattern = citationPattern
        let matches = pattern.matches(in: plain, range: NSRange(plain.startIndex..., in: plain))
        for match in matches.reversed() {
            guard let r = Range(match.range, in: plain),
                let numberRange = Range(match.range(at: 1), in: plain),
                let lower = AttributedString.Index(r.lowerBound, within: s),
                let upper = AttributedString.Index(r.upperBound, within: s)
            else { continue }
            // Word joiner + no-break spaces keep the marker on the same line as the word it cites.
            var marker = AttributedString("\u{202F}\(plain[numberRange])\u{202F}")
            marker.font = .system(size: baseSize - 4, weight: .semibold)
            marker.foregroundColor = DS.Color.textSecondary
            marker.backgroundColor = DS.Color.bubble
            marker.baselineOffset = 3
            var joined = AttributedString("\u{2060}")
            joined.append(marker)
            s.replaceSubrange(lower..<upper, with: joined)
        }
    }
}

// MARK: - Views

/// Opens place links from answers on the Map page (`MapLink`). A class, made once where answers
/// show, so the environment value keeps its identity and answers don't redraw for it. Without
/// one, map links do nothing.
@MainActor
final class MapLinkOpener {
    private let open: @MainActor (MapLink) -> Void

    init(_ open: @escaping @MainActor (MapLink) -> Void) {
        self.open = open
    }

    func callAsFunction(_ link: MapLink) { open(link) }
}

private struct OpenMapLinkKey: EnvironmentKey {
    static let defaultValue: MapLinkOpener? = nil
}

extension EnvironmentValues {
    var openMapLink: MapLinkOpener? {
        get { self[OpenMapLinkKey.self] }
        set { self[OpenMapLinkKey.self] = newValue }
    }
}

struct MarkdownView: View {
    let text: String
    @Environment(\.openMapLink) private var openMapLink

    var body: some View {
        let blocks = MarkdownParser.parse(text)
        VStack(alignment: .leading, spacing: 0) {
            // While streaming only the last block changes; equatable blocks skip the rest.
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                MarkdownBlockView(block: block)
                    .equatable()
                    .padding(.top, index == 0 ? 0 : spacing(before: block, after: blocks[index - 1]))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Belt and braces for `MarkdownInline.attributed`, which already drops other links. Map
        // links never reach the system: they open here or not at all.
        .environment(\.openURL, OpenURLAction { [openMapLink] url in Self.open(url, map: openMapLink) })
    }

    /// Links open on the main thread, where SwiftUI calls this.
    nonisolated private static func open(_ url: URL, map: MapLinkOpener?) -> OpenURLAction.Result {
        if let place = MapLink(url: url) {
            guard let map else { return .discarded }
            MainActor.assumeIsolated { map(place) }
            return .handled
        }
        return MarkdownInline.isAllowedLink(url) ? .systemAction : .discarded
    }

    private func spacing(before block: MarkdownBlock, after previous: MarkdownBlock) -> CGFloat {
        switch (previous, block) {
        case (.listItem, .listItem): return 6
        case (_, .heading): return 22
        case (.heading, _): return 8
        default: return 14
        }
    }
}

struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownInline.attributed(text, baseSize: headingSize(level)))
                .font(.system(size: headingSize(level), weight: .semibold))
                .foregroundStyle(DS.Color.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(let text):
            bodyText(text)

        case .listItem(let level, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .font(marker == "•" ? .system(size: 15, weight: .bold) : DS.Font.body.monospacedDigit())
                    .foregroundStyle(marker == "•" ? DS.Color.textSecondary : DS.Color.textPrimary)
                    .frame(minWidth: 14, alignment: .trailing)
                bodyText(text)
            }
            .padding(.leading, CGFloat(level) * 22 + 2)

        case .code(let language, let text):
            CodeBlockView(language: language, code: text)

        case .quote(let text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: DS.Radius.bar, style: .continuous)
                    .fill(DS.Color.borderHeavy)
                    .frame(width: 3)
                Text(MarkdownInline.attributed(text))
                    .font(DS.Font.body)
                    .lineSpacing(DS.Font.bodyLineSpacing)
                    .foregroundStyle(DS.Color.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .table(let header, let rows):
            MarkdownTableView(header: header, rows: rows)

        case .rule:
            Hairline().padding(.vertical, 6)
        }
    }

    private func bodyText(_ text: String) -> some View {
        Text(MarkdownInline.attributed(text))
            .font(DS.Font.body)
            .lineSpacing(DS.Font.bodyLineSpacing)
            .foregroundStyle(DS.Color.textPrimary)
            .tint(DS.Color.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: 22
        case 2: 19
        case 3: 17
        default: 15
        }
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "text" : language)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textSecondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                } label: {
                    ZStack(alignment: .trailing) {
                        HStack(spacing: 4) {
                            Icon(copied ? .check : .copy, size: DS.IconSize.s)
                            Text(copied ? "Copied" : "Copy")
                        }
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textSecondary)
                        .id(copied)
                        .transition(.morph)
                    }
                    .animation(DS.Motion.morph, value: copied)
                }
                .buttonStyle(PressableButtonStyle())
                .task(id: copied) {
                    guard copied else { return }
                    do { try await ActiveClock.sleep(1.5) } catch { return }
                    copied = false
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            Hairline()
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(DS.Font.mono)
                    .lineSpacing(3)
                    .foregroundStyle(DS.Color.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(14)
            }
        }
        .cardSurface()
    }
}

struct MarkdownTableView: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        cellText(cell, header: true)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Hairline().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            cellText(cell, header: false)
                        }
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(DS.Color.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        }
    }

    private func cellText(_ text: String, header: Bool) -> some View {
        Text(MarkdownInline.attributed(text, baseSize: 14))
            .font(header ? DS.Font.calloutMedium : DS.Font.callout)
            .foregroundStyle(DS.Color.textPrimary)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minWidth: 90, maxWidth: 320, alignment: .leading)
            .background(header ? DS.Color.surfaceSecondary : Color.clear)
    }
}
