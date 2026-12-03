import SwiftUI

/// What a Library holds, one item per row: its name and, in quieter text, what it's for. The
/// descriptions wrap rather than truncate.
struct LibraryContentsList: View {
    let lines: [RecommendedLibrary.Line]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(lines, id: \.title) { line in
                VStack(alignment: .leading, spacing: 1) {
                    Text(line.title)
                        .font(DS.Font.captionMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                    if let detail = line.detail, !detail.isEmpty {
                        Text(detail)
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.Color.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
