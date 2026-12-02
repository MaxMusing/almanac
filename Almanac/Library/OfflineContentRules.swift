import AppKit
import WebKit

/// Keeps the web views that show Library articles and maps off the network.
///
/// Everything they show comes from the app's own schemes (`zim://`, `almanac-map://`). A WebKit
/// content blocker refuses any page resource from the web (pictures, styles, scripts, frames,
/// fetches, sockets) before a request is made, so a Library page can't phone home even if its
/// HTML points somewhere. Links the reader clicks still open in the default browser: the
/// navigation delegates hand those to `NSWorkspace` before any load starts
/// (`ExternalNavigationPolicy`).
@MainActor
enum OfflineContentRules {
    nonisolated static let identifier = "io.github.maxmusing.almanac.offline-only"

    /// Content blocker regexes have no alternation, so each scheme gets its own rule.
    nonisolated static let blockedSchemes = ["https?", "wss?", "ftp"]

    nonisolated static var json: String {
        let rules = blockedSchemes.map { scheme in
            #"{"trigger":{"url-filter":"^\#(scheme)://"},"action":{"type":"block"}}"#
        }
        return "[" + rules.joined(separator: ",") + "]"
    }

    private static var compiled: WKContentRuleList?
    private static var compiling = false
    /// Controllers created before the rules finished compiling; they get them as soon as they're ready.
    private static var waiting: [WKUserContentController] = []

    /// Compiles the rules ahead of the first web view. Called at launch; compiling takes a few
    /// milliseconds, and WebKit caches the result on disk between launches.
    static func prepare() {
        guard compiled == nil, !compiling else { return }
        compiling = true
        Task { @MainActor in
            let list: WKContentRuleList? = try? await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier, encodedContentRuleList: json)
            compiling = false
            guard let list else {
                NSLog("Almanac: offline content rules didn't compile")
                return
            }
            compiled = list
            for controller in waiting { controller.add(list) }
            waiting = []
        }
    }

    /// Adds the rules to a web view's content controller (now, or once they're compiled).
    static func install(in controller: WKUserContentController) {
        if let compiled {
            controller.add(compiled)
            return
        }
        waiting.append(controller)
        prepare()
    }
}

/// What the article, reader and map web views do with a navigation. Web links open in the default
/// browser, but only when the reader clicked one (a page's script can't send them anywhere), and
/// the web views themselves only go to the app's own pages.
enum ExternalNavigationPolicy {
    enum Decision: Equatable {
        /// Hand it to the default browser (and cancel it in the web view).
        case openExternally
        case cancel
        /// The web view may load it: Library articles, the map page, about:blank.
        case allow
    }

    static let appSchemes: Set<String> = [ZimSchemeHandler.scheme, MapSchemeHandler.scheme, "about"]

    static func decide(url: URL?, navigationType: WKNavigationType) -> Decision {
        guard let scheme = url?.scheme?.lowercased() else { return .cancel }
        if scheme == "http" || scheme == "https" { return navigationType == .linkActivated ? .openExternally : .cancel }
        return appSchemes.contains(scheme) ? .allow : .cancel
    }

    /// Opens a clicked web link in the default browser. True when the web view may go ahead.
    @MainActor
    static func allows(_ action: WKNavigationAction) -> Bool {
        let url = action.request.url
        switch decide(url: url, navigationType: action.navigationType) {
        case .allow:
            return true
        case .openExternally:
            if let url { NSWorkspace.shared.open(url) }
            return false
        case .cancel:
            return false
        }
    }
}
