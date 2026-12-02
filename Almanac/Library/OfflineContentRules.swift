import AppKit
import WebKit
import os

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

    private static let log = Logger(subsystem: "io.github.maxmusing.almanac", category: "offline")

    /// Controllers created before the rules finished compiling; they get them as soon as they're ready.
    private static var waiting: [WKUserContentController] = []

    private static let gate = RuleListGate<WKContentRuleList>(
        compile: { try await OfflineContentRules.compile() },
        discard: {
            // A stale or damaged copy in WebKit's on-disk cache can make compiling fail.
            try? await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: OfflineContentRules.identifier)
        },
        ready: { list in
            for controller in OfflineContentRules.waiting { controller.add(list) }
            OfflineContentRules.waiting = []
        })

    /// Compiles the rules ahead of the first web view. Called at launch; compiling takes a few
    /// milliseconds, and WebKit caches the result on disk between launches.
    static func prepare() {
        gate.start()
    }

    /// Adds the rules to a web view's content controller (now, or once they're compiled).
    static func install(in controller: WKUserContentController) {
        if let list = gate.value {
            controller.add(list)
            return
        }
        waiting.append(controller)
        gate.start()
    }

    /// Runs `load` once the rules are compiled, so a web view whose controller went through
    /// `install` has them before its first article loads. That's at once, normally: they're
    /// compiled at launch. When they can't be compiled, runs `blocked` instead: no article loads
    /// without them. (The map shows only bundled content and doesn't wait.)
    static func whenReady(load: @escaping @MainActor () -> Void, blocked: @escaping @MainActor () -> Void) {
        if gate.value != nil {
            load()
            return
        }
        Task {
            if await gate.wait() != nil {
                load()
            } else {
                log.error("Article not loaded: the offline content rules didn't compile")
                blocked()
            }
        }
    }

    private static func compile() async throws -> WKContentRuleList {
        do {
            let list: WKContentRuleList? = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier, encodedContentRuleList: json)
            guard let list else { throw CocoaError(.featureUnsupported) }
            return list
        } catch {
            log.error("Offline content rules didn't compile: \(String(describing: error), privacy: .public)")
            throw error
        }
    }
}

/// Compiles something once for everyone who needs it. Callers wait for the same attempt; a failed
/// compile is retried once after `discard`; after two failures waiters get nil, and the next wait
/// tries again. `ready` runs with the result before any waiter resumes.
@MainActor
final class RuleListGate<Value> {
    private let compile: @MainActor () async throws -> Value
    private let discard: @MainActor () async -> Void
    private let ready: @MainActor (Value) -> Void
    private(set) var value: Value?
    private(set) var failed = false
    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(
        compile: @escaping @MainActor () async throws -> Value, discard: @escaping @MainActor () async -> Void,
        ready: @escaping @MainActor (Value) -> Void = { _ in }
    ) {
        self.compile = compile
        self.discard = discard
        self.ready = ready
    }

    /// Starts compiling, unless it's done or under way.
    func start() {
        guard value == nil, !running else { return }
        running = true
        failed = false
        Task { await run() }
    }

    /// The compiled value, at once when there is one; nil when compiling failed twice.
    func wait() async -> Value? {
        if let value { return value }
        start()
        await withCheckedContinuation { continuation in waiters.append(continuation) }
        return value
    }

    private func run() async {
        var result: Value?
        do {
            result = try await compile()
        } catch {
            await discard()
            result = try? await compile()
        }
        value = result
        failed = result == nil
        running = false
        if let result { ready(result) }
        let resumed = waiters
        waiters = []
        for waiter in resumed { waiter.resume() }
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
