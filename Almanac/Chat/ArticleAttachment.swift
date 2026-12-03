import SwiftUI

/// "Ask about this article": the article rides along with the next message as context.
extension ChatController {
    /// Starts a new chat with the article attached, from the full-page Library.
    func askAbout(_ ref: ArticleRef) {
        newChat()
        attach(ref)
    }

    /// Attaches the article to the current chat's next message, from the reader inspector.
    func attach(_ ref: ArticleRef) {
        composer.attachment = Citation(
            id: UUID().uuidString, index: 0, title: ref.title, path: ref.path, archiveID: ref.archiveID,
            snippet: nil)
        composerFocusToken += 1
    }

    /// What the model sees for a message: user turns carry their attached article's text.
    func engineContent(for message: ChatMessage) -> String {
        guard message.role == .user, let article = message.citations.first else { return message.content }
        let text = library.readPlain(archiveID: article.archiveID, path: article.path, maxChars: 6000) ?? ""
        guard !text.isEmpty else { return message.content }
        let source = library.displayName(archiveID: article.archiveID)
        return """
            The user is reading this article from the \(source) in their Library:

            # \(article.title)
            \(text)

            ---
            \(message.content)
            """
    }
}

/// The attached article, shown above the composer's text.
struct ComposerAttachmentBar: View {
    @ObservedObject var composer: ComposerModel

    var body: some View {
        if let article = composer.attachment {
            let source = LibraryService.shared.citationSource(archiveID: article.archiveID)
            HStack {
                ArticleChip(
                    title: article.title, subtitle: source.label, spokenSubtitle: source.spokenLabel(),
                    onRemove: { DS.Motion.snap { composer.attachment = nil } })
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
            .padding(.horizontal, 12)
            .padding(.bottom, -6)
        }
    }
}

/// A compact article card, like a file attachment.
struct ArticleChip: View {
    let title: String
    var subtitle: String
    /// What VoiceOver reads for the subtitle, when it differs ("Source: Wikipedia, edition Oct 2026").
    var spokenSubtitle: String? = nil
    var onRemove: (() -> Void)? = nil
    var onOpen: (() -> Void)? = nil
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Icon(.fileText, size: DS.IconSize.s)
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).fill(DS.Color.accent))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(DS.Font.uiMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title), \(spokenSubtitle ?? subtitle)")
            .accessibilityAddTraits(onOpen == nil ? [] : .isButton)
            .accessibilityAction { onOpen?() }
            if let onRemove {
                Button(action: onRemove) {
                    Icon(.x, size: 10, weight: .bold)
                        .foregroundStyle(DS.Color.textSecondary)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(DS.Color.hover))
                        .contentShape(Circle())
                }
                .buttonStyle(PressableButtonStyle(scale: DS.Motion.iconPressScale))
                .help("Remove article")
                .accessibilityLabel("Remove article")
                .opacity(hovering ? 1 : 0.7)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, onRemove == nil ? 14 : 8)
        .padding(.vertical, 6)
        .frame(maxWidth: 300, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .fill(hovering && onOpen != nil ? DS.Color.hover : DS.Color.surfaceSecondary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Color.borderLight, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .onTapGesture { onOpen?() }
        .pointerHover($hovering)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The floating pill at the bottom of an article, in the inspector and the full-page Library.
struct AskAboutArticleButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Icon(.chatText, size: DS.IconSize.m)
                Text("Ask about this article")
                    .font(DS.Font.uiMedium)
            }
            .foregroundStyle(DS.Color.textPrimary)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(Capsule(style: .continuous).fill(DS.Color.composer))
            .overlay(Capsule(style: .continuous).strokeBorder(DS.Color.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }
}
