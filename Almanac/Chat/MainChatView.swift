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
            switch chat.destination {
            case .library:
                LibraryDestinationView(showsNewChat: columns == .detailOnly)
            case .map:
                MapDestinationView(showsNewChat: columns == .detailOnly)
            case .chat:
                ConversationView()
                    .inspector(isPresented: $chat.readerVisible) {
                        ReaderPanel(enters: chat.readerEnters)
                            .id(chat.readerSession)
                            .inspectorColumnWidth(
                                min: DS.Layout.readerMin, ideal: DS.Layout.readerIdeal, max: DS.Layout.readerMax)
                    }
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            if columns == .detailOnly {
                                Button {
                                    chat.newChat()
                                } label: {
                                    Image(icon: .notePencil)
                                }
                                .help("New chat (⌘N)")
                                .accessibilityLabel("New chat")
                            }
                        }
                        if #available(macOS 26.0, *) {
                            ToolbarSpacer(.flexible)
                        }
                        ToolbarItem(placement: .automatic) {
                            if !chat.readerVisible {
                                Button {
                                    chat.openLibrary()
                                } label: {
                                    Image(icon: .book)
                                }
                                .help("Reader (⌥⌘R)")
                                .accessibilityLabel("Show reader")
                            }
                        }
                    }
                    .navigationTitle(chat.selectedThread?.title ?? "Almanac")
                    .toolbarBackground(.hidden, for: .windowToolbar)
            }
        }
        .overlay {
            // Snaps open and closed, like Raycast: a palette is a power tool.
            if chat.showThreadSearch {
                SearchPalette()
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(1))
            ZimWebView.prewarm()
        }
    }
}
