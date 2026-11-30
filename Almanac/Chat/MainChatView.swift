import SwiftUI

struct MainChatView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var chat: ChatController
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(
                    min: DS.Layout.sidebarMin, ideal: DS.Layout.sidebarIdeal, max: DS.Layout.sidebarMax)
        } detail: {
            ConversationView()
                .inspector(isPresented: $chat.readerVisible) {
                    ReaderPanel()
                        .inspectorColumnWidth(
                            min: DS.Layout.readerMin, ideal: DS.Layout.readerIdeal, max: DS.Layout.readerMax)
                }
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        if columns == .detailOnly {
                            Button { chat.newChat() } label: {
                                Image(systemName: "square.and.pencil")
                            }
                            .help("New chat (⌘N)")
                        }
                    }
                    if #available(macOS 26.0, *) {
                        ToolbarSpacer(.flexible)
                    }
                    ToolbarItem(placement: .automatic) {
                        if !chat.readerVisible {
                            Button { chat.openLibrary() } label: {
                                Image(systemName: "book")
                            }
                            .help("Library (⇧⌘F)")
                        }
                    }
                }
                .navigationTitle(chat.selectedThread?.title ?? "Almanac")
                .toolbarBackground(.hidden, for: .windowToolbar)
        }
        .overlay {
            if chat.showThreadSearch {
                SearchPalette()
                    .transition(.opacity)
            }
        }
        .animation(DS.Motion.fade, value: chat.showThreadSearch)
    }
}
