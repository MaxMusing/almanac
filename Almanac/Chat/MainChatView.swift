import SwiftUI

struct MainChatView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var chat: ChatController
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        ZStack {
            AlmanacBackground()
            HStack(spacing: 0) {
                SidebarView()
                    .frame(width: AlmanacTheme.sidebarWidth)
                Divider()
                ConversationView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if chat.readerVisible {
                    Divider()
                    ReaderPanel()
                        .frame(width: AlmanacTheme.readerWidth)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: chat.readerVisible)
        .overlay(alignment: .top) {
            if let boot = app.bootMessage {
                Text(boot)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
            }
        }
    }
}
