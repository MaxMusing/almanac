import AppKit
import SwiftUI

/// What Almanac says about itself: how it treats your privacy, where its source is, and whose
/// work it's built on. The notices come from THIRD_PARTY_NOTICES.md, bundled with the app, so the
/// window and the repository never disagree.
enum AboutAlmanac {
    static let windowID = "acknowledgements"
    static let sourceURL = URL(string: "https://github.com/MaxMusing/almanac")!

    /// The privacy promise, in one place for onboarding, About and Acknowledgements.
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

    /// The standard About panel, with the privacy promise and the source link as its credits.
    @MainActor
    static func showAboutPanel() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }

    static var credits: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 6
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ]
        let text = NSMutableAttributedString(string: privacy + "\n", attributes: base)
        text.append(NSAttributedString(string: "Free software under the GPL-3.0. ", attributes: base))
        var link = base
        link[.link] = sourceURL
        text.append(NSAttributedString(string: "Source code", attributes: link))
        text.append(NSAttributedString(string: "\nAcknowledgements are in the Help menu.", attributes: base))
        return text
    }
}

/// THIRD_PARTY_NOTICES.md split into the readable part and the full license texts, which the
/// window shows folded away.
struct Notices: Equatable {
    struct License: Equatable, Identifiable {
        var title: String
        var text: String
        var id: String { title }
    }

    var body: String
    var licenses: [License]

    static let licenseHeading = "## License texts"

    /// `# Title` is dropped (the window draws its own). Under "## License texts", each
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

/// Help › Acknowledgements: the privacy promise, the source, and every third-party notice.
struct AcknowledgementsView: View {
    private let notices = Notices.parse(AboutAlmanac.noticesMarkdown)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.bottom, 20)
                privacy
                    .padding(.bottom, 26)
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
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, DS.Space.xxxl)
            .padding(.top, 28)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity)
        }
        .background(DS.Color.surface)
        .frame(minWidth: 520, idealWidth: 680, minHeight: 420, idealHeight: 720)
    }

    private var header: some View {
        HStack(spacing: 14) {
            AlmanacMark(size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("Acknowledgements")
                    .font(DS.Font.title)
                    .foregroundStyle(DS.Color.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(AboutAlmanac.version.isEmpty ? "Almanac" : "Almanac \(AboutAlmanac.version)")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
            }
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Icon(.wifiSlash, size: DS.IconSize.s, weight: .bold)
                    .foregroundStyle(DS.Color.textSecondary)
                Text(AboutAlmanac.privacy)
                    .font(DS.Font.callout)
                    .lineSpacing(2)
                    .foregroundStyle(DS.Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Link(destination: AboutAlmanac.sourceURL) {
                Text("Almanac's source code on GitHub")
                    .font(DS.Font.uiMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                    .underline()
            }
            .padding(.leading, DS.IconSize.s + 10)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .tourAnchor("acknowledgements-privacy")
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

/// About Almanac with the privacy promise, and Help › Acknowledgements.
struct AboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Almanac") { AboutAlmanac.showAboutPanel() }
        }
        CommandGroup(replacing: .help) {
            Button("Acknowledgements") { openWindow(id: AboutAlmanac.windowID) }
            Button("Almanac on GitHub") { NSWorkspace.shared.open(AboutAlmanac.sourceURL) }
        }
    }
}
