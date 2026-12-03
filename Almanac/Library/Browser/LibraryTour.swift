import Foundation

/// UI tour stops for the full-page Library and the map.
@MainActor
enum LibraryTour {
    static var steps: [UITour.Step] {
        [
            .init(name: "30-library-home", settle: 1.6) { app in
                app.chat.readerVisible = false
                app.browser.resetForTour()
                app.chat.show(.library)
                app.browser.loadFeatured()
            },
            // The empty toolbar field with the caret in it: one capsule, nothing nested inside.
            .init(name: "30b-library-search-focused", settle: 0.6) { app in
                app.browser.focusSearch()
            },
            .init(name: "31-library-search", settle: 1.4) { app in
                app.browser.search("water")
            },
            .init(name: "32-library-article", settle: 1.5) { app in
                let ref =
                    app.browser.featured?.ref
                    ?? app.library.reader.article(titled: "Earth", preferring: app.library.primaryArchiveID)
                if let ref { app.browser.openArticle(ref) }
                let started = Date()
                while app.browser.page.readyRef == nil, Date().timeIntervalSince(started) < 10 {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            },
            .init(name: "33-library-find", settle: 1.0) { app in
                app.browser.page.find("the")
                app.browser.page.showFind()
            },
            .init(name: "34-library-ask", settle: 1.0) { app in
                app.browser.page.closeFind()
                if let ref = app.browser.currentArticle {
                    app.chat.askAbout(
                        ArticleRef(archiveID: ref.archiveID, path: ref.path, title: app.browser.page.title ?? ref.title))
                }
            },
            .init(name: "34b-library-stalled", settle: 0.8) { app in
                app.chat.composer.attachment = nil
                app.browser.page.showStalledForTour()
            },
            .init(name: "35-map", settle: 4.0) { app in
                app.chat.composer.attachment = nil
                app.chat.show(.map)
            },
            // ⌘F on the Map page: the caret in the toolbar's place search.
            .init(name: "35b-map-search-focused", settle: 0.6) { app in
                app.maps.controller.focusSearch()
            },
            .init(name: "36-map-search", settle: 1.2) { app in
                app.maps.controller.search("Toron")
            },
            .init(name: "37-map-place", settle: 4.0) { app in
                app.maps.controller.chooseResult()
            },
            .init(name: "38-map-pins", settle: 4.0) { app in
                app.maps.controller.clearSelection()
                app.maps.controller.zoom(by: -5)
            },
        ]
    }
}
