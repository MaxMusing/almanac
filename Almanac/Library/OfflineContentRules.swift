import WebKit

/// Keeps the web views that show Library articles and maps off the network.
///
/// Everything they show comes from the app's own schemes (`zim://`, `almanac-map://`). A WebKit
/// content blocker refuses any page resource from the web (pictures, styles, scripts, frames,
/// fetches, sockets) before a request is made, so a Library page can't phone home even if its
/// HTML points somewhere. Links the reader clicks still open in the default browser: the
/// navigation delegates hand those to `NSWorkspace` before any load starts.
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
            let store = WKContentRuleListStore.default()
            let list: WKContentRuleList? = try? await store.compileContentRuleList(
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
