import SwiftUI

/// Trailing controls for a download row in Settings and on the Maps screen: the percentage while
/// it runs, Pause or Resume, and Cancel.
struct DownloadRowControls: View {
    @EnvironmentObject private var app: AppState
    let group: DownloadGroup

    var body: some View {
        HStack(spacing: 6) {
            if group.state == .paused {
                Button("Resume") { app.resumeDownload(group.id) }
                    .buttonStyle(SecondaryButtonStyle())
            } else {
                Text("\(Int(group.barFraction * 100))%")
                    .font(DS.Font.ui.monospacedDigit())
                    .foregroundStyle(DS.Color.textSecondary)
                    .padding(.trailing, 2)
                if group.state != .verifying {
                    IconButton(icon: .pause, help: "Pause", size: 26, iconSize: DS.IconSize.s) {
                        app.pauseDownload(group.id)
                    }
                }
            }
            DownloadCancelButton(ids: [group.id])
        }
    }
}

/// Cancel for one or more downloads. Asks first when it would throw away a sizable download.
struct DownloadCancelButton: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var downloads: DownloadManager
    let ids: [String]
    var size: CGFloat = 26
    var iconSize: CGFloat = DS.IconSize.s
    @State private var confirming = false

    private var downloadedBytes: Int64 {
        ids.compactMap { downloads.group($0) }.reduce(0) { $0 + $1.downloadedBytes }
    }

    var body: some View {
        let title: String = ids.count > 1 ? "Cancel Downloads" : "Cancel Download"
        let question: String = ids.count > 1 ? "Cancel \(ids.count) downloads?" : "Cancel download?"
        IconButton(icon: .x, help: title, size: size, iconSize: iconSize) {
            if downloadedBytes >= DownloadGroup.confirmCancelBytes {
                confirming = true
            } else {
                cancel()
            }
        }
        .alert(question, isPresented: $confirming) {
            Button(title, role: .destructive, action: cancel)
            Button("Keep", role: .cancel) {}
        } message: {
            Text("You'll lose \(Format.bytes(downloadedBytes)) downloaded so far.")
        }
    }

    private func cancel() {
        for id in ids { app.cancelDownload(id) }
    }
}
