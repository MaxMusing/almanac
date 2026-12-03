import AppKit
import SwiftUI

/// The Library's front page: a featured article, recently read, and every collection on this Mac.
struct LibraryHomeView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var library: LibraryService
    @State private var archives: [LibraryArchiveInfo] = []

    static let width: CGFloat = 900

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                header
                if library.openItems.isEmpty {
                    emptyLibrary
                } else {
                    FeaturedArticleCard()
                    if !browser.visibleRecents.isEmpty {
                        recents
                    }
                    collections
                }
                MyFilesShelf()
            }
            .frame(maxWidth: Self.width, alignment: .leading)
            .padding(.horizontal, DS.Space.xxxl)
            .padding(.top, 28)
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity)
        }
        .myFilesDropTarget()
        .onAppear {
            refresh()
            browser.loadFeatured()
        }
        .onChange(of: library.openItems.map(\.id)) { refresh() }
    }

    private func refresh() {
        archives = library.archiveInfo()
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Library")
                    .font(DS.Font.display)
                    .foregroundStyle(DS.Color.textPrimary)
                HStack(spacing: 5) {
                    Icon(.wifiSlash, size: DS.IconSize.xs, weight: .bold)
                    Text(subtitle)
                }
                .font(DS.Font.ui)
                .foregroundStyle(DS.Color.textSecondary)
            }
            Spacer(minLength: 0)
            if !library.openItems.isEmpty {
                Button {
                    browser.openRandom()
                } label: {
                    HStack(spacing: 6) {
                        Icon(.shuffle, size: DS.IconSize.s)
                        Text("Random article")
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .tourAnchor("library-random")
            }
        }
    }

    private var subtitle: String {
        let n = library.openItems.count
        if n == 0 { return "Nothing downloaded yet" }
        return "\(n) \(n == 1 ? "collection" : "collections") on this Mac · Works offline"
    }

    private var emptyLibrary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Wikipedia, WikiMed and more in Settings. Once downloaded, everything here works without the internet.")
                .font(DS.Font.callout)
                .foregroundStyle(DS.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Settings") { app.openSettings(.library) }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    // MARK: Recently read

    private var recents: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Recently read")
                .padding(.horizontal, 10)
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], alignment: .leading,
                spacing: 2
            ) {
                ForEach(browser.visibleRecents.prefix(6)) { recent in
                    RecentArticleRow(recent: recent)
                }
            }
        }
    }

    // MARK: Collections

    private var collections: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "On this Mac")
                .padding(.horizontal, 10)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], alignment: .leading, spacing: 12) {
                ForEach(archives) { info in
                    CollectionCard(info: info)
                }
                MapCollectionCard()
            }
        }
    }
}

// MARK: - Featured

private struct FeaturedArticleCard: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var library: LibraryService
    @State private var hovering = false

    var body: some View {
        Group {
            if let featured = browser.featured {
                card(featured)
                    .transition(.opacity)
            } else {
                placeholder
                    .transition(.opacity)
            }
        }
        .animation(DS.Motion.reveal, value: browser.featured?.ref)
    }

    private func card(_ featured: FeaturedArticle) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("From \(library.displayName(archiveID: featured.ref.archiveID))")
                    .font(DS.Font.captionMedium)
                    .foregroundStyle(DS.Color.textTertiary)
                Text(featured.ref.title)
                    .font(.system(size: 26, weight: .semibold, design: .serif))
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(2)
                Text(featured.excerpt)
                    .font(DS.Font.callout)
                    .lineSpacing(3)
                    .foregroundStyle(DS.Color.textSecondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Button("Read article") { browser.openArticle(featured.ref) }
                        .buttonStyle(PrimaryButtonStyle(height: 32))
                    Button {
                        browser.loadFeatured(force: true)
                    } label: {
                        HStack(spacing: 6) {
                            if browser.loadingFeatured {
                                Spinner(size: 11)
                            } else {
                                Icon(.shuffle, size: DS.IconSize.xs, weight: .bold)
                            }
                            Text("Another")
                        }
                    }
                    .buttonStyle(GhostButtonStyle(height: 32))
                    .disabled(browser.loadingFeatured)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let data = featured.image, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .accessibilityHidden(true)
                    .frame(width: 300)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .overlay(alignment: .leading) { Rectangle().fill(DS.Color.borderLight).frame(width: 1) }
            }
        }
        .frame(height: 248)
        .background(DS.Color.surfaceSecondary)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous)
                .strokeBorder(DS.Color.borderLight, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous))
        .onTapGesture { browser.openArticle(featured.ref) }
        .tourAnchor("library-featured")
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous)
            .fill(DS.Color.surfaceSecondary)
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous)
                    .strokeBorder(DS.Color.borderLight, lineWidth: 1)
            )
            .frame(height: 248)
    }
}

// MARK: - Rows and cards

private struct RecentArticleRow: View {
    @EnvironmentObject private var browser: LibraryBrowser
    @EnvironmentObject private var library: LibraryService
    let recent: RecentArticle

    var body: some View {
        Button {
            browser.openArticle(recent.ref)
        } label: {
            HStack(spacing: 10) {
                Icon(.fileText, size: DS.IconSize.s)
                    .foregroundStyle(DS.Color.textTertiary)
                    .frame(width: 18)
                Text(recent.ref.title)
                    .font(DS.Font.ui)
                    .foregroundStyle(DS.Color.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Self.relative(recent.readAt))
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
    }

    static func relative(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 { return "Just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}

private struct CollectionCard: View {
    @EnvironmentObject private var browser: LibraryBrowser
    let info: LibraryArchiveInfo
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                CollectionIcon(data: info.illustration, fallback: .library)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name)
                        .font(DS.Font.headline)
                        .foregroundStyle(DS.Color.textPrimary)
                        .lineLimit(1)
                    Text(info.edition)
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                        .lineLimit(1)
                }
            }
            Text(info.summary ?? " ")
                .font(DS.Font.ui)
                .foregroundStyle(DS.Color.textSecondary)
                .lineLimit(2, reservesSpace: true)
            HStack(spacing: 6) {
                Text(info.articleCount > 0 ? "\(info.articleCount.formatted()) articles" : "")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
                Spacer(minLength: 0)
                Button {
                    browser.openRandom(archiveID: info.id)
                } label: {
                    Icon(.shuffle, size: DS.IconSize.s)
                }
                .buttonStyle(GhostButtonStyle(height: 26))
                .help("Random article")
                .accessibilityLabel("Random article from \(info.name)")
                if info.mainPath != nil {
                    Button("Open") { browser.openMainPage(archiveID: info.id) }
                        .buttonStyle(SecondaryButtonStyle(height: 26))
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .fill(hovering ? DS.Color.hover : DS.Color.surfaceSecondary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Color.borderLight, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .onTapGesture { browser.openMainPage(archiveID: info.id) }
        .pointerHover($hovering)
    }
}

struct CollectionIcon: View {
    var data: Data?
    var fallback: Icon.Name

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(4)
            } else {
                Icon(fallback, size: DS.IconSize.l)
                    .foregroundStyle(DS.Color.textSecondary)
            }
        }
        .frame(width: 38, height: 38)
        .background(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).fill(DS.Color.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).strokeBorder(DS.Color.borderLight, lineWidth: 1)
        )
        .accessibilityHidden(true)
    }
}
