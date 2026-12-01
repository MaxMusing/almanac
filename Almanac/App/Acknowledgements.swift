import SwiftUI

/// What Almanac says about itself: how it treats your privacy, where its source is, and whose
/// work it's built on. Settings › About shows it; the notices come from THIRD_PARTY_NOTICES.md,
/// bundled with the app, so About › Acknowledgements and the repository never disagree.
enum AboutAlmanac {
    static let sourceURL = URL(string: "https://github.com/MaxMusing/almanac")!

    /// The privacy promise, in one place for onboarding and About.
    static let privacy =
        "Nothing you ask leaves your Mac. Almanac goes online only to download models from Hugging Face, "
        + "Library collections from Kiwix and maps from GitHub, and to check for updates, which you can turn off in Settings. "
        + "No analytics."

    /// The short form, under the onboarding subtitle that already says nothing you ask leaves the Mac.
    static let privacyShort =
        "Almanac goes online only for the downloads you choose and to check for updates, which you can turn off in Settings. No analytics."

    static var noticesMarkdown: String {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleShortVersionString"] as? String ?? ""
    }

    static var build: String {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleVersion"] as? String ?? ""
    }

    /// "Almanac 0.1.0 (12)".
    static var versionLine: String { Self.versionLine(version: version, build: build) }

    static func versionLine(version: String, build: String) -> String {
        guard !version.isEmpty else { return "Almanac" }
        return build.isEmpty || build == version ? "Almanac \(version)" : "Almanac \(version) (\(build))"
    }
}

/// THIRD_PARTY_NOTICES.md split into the readable part and the full license texts, which the
/// page shows folded away.
struct Notices: Equatable {
    struct License: Equatable, Identifiable {
        var title: String
        var text: String
        var id: String { title }
    }

    var body: String
    var licenses: [License]

    static let licenseHeading = "## License texts"

    /// `# Title` is dropped (the page draws its own). Under "## License texts", each
    /// `### Name` is followed by one fenced block holding that license's text.
    static func parse(_ markdown: String) -> Notices {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let split = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == licenseHeading } ?? lines.count
        var head = Array(lines[..<split])
        let firstText = head.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if let first = firstText, head[first].hasPrefix("# ") { head.remove(at: first) }

        var licenses: [License] = []
        var intro: [String] = []
        var title: String?
        var text: [String] = []
        var fenced = false
        for line in lines.dropFirst(split + 1) {
            if line.hasPrefix("```") {
                if fenced, let current = title {
                    licenses.append(License(title: current, text: text.joined(separator: "\n")))
                    title = nil
                    text = []
                }
                fenced.toggle()
            } else if fenced {
                text.append(line)
            } else if line.hasPrefix("### ") {
                title = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            } else if title == nil, licenses.isEmpty {
                intro.append(line)
            }
        }
        var body = head.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !licenses.isEmpty {
            let introText = intro.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            body += "\n\n" + licenseHeading + (introText.isEmpty ? "" : "\n\n" + introText)
        }
        return Notices(body: body, licenses: licenses)
    }
}

/// Settings › About › Acknowledgements (also Help › Acknowledgements): every third-party
/// notice, with the license texts folded away.
struct AcknowledgementsPage: View {
    private let notices = Notices.parse(AboutAlmanac.noticesMarkdown)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MarkdownView(text: notices.body)
                .tourAnchor("acknowledgements-notices")
            if !notices.licenses.isEmpty {
                VStack(spacing: 0) {
                    ForEach(notices.licenses) { license in
                        if license.id != notices.licenses.first?.id { Hairline().padding(.leading, 16) }
                        LicenseTextRow(license: license)
                    }
                }
                .cardSurface()
                .padding(.top, 16)
            }
        }
    }
}

/// One license, folded by default: these texts are long, and few people open them.
private struct LicenseTextRow: View {
    let license: Notices.License
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                DS.Motion.perform(DS.Motion.disclose) { open.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text(license.title)
                        .font(DS.Font.ui)
                        .foregroundStyle(DS.Color.textPrimary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Icon(.caretRight, size: DS.IconSize.xs, weight: .bold)
                        .foregroundStyle(DS.Color.textTertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")

            if open {
                Text(license.text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(DS.Color.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
            }
        }
    }
}
