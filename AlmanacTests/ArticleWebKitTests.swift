import WebKit
import XCTest

@testable import Almanac

/// Real WebKit, real ZIM: a Library article loaded the way the app loads it, checked from inside
/// the page. Covers the zim:// Content-Security-Policy, the offline content rules, the in-memory
/// data store and script-started navigation. No network is needed: every web request in here is
/// meant to be blocked.
@MainActor
final class ArticleWebKitTests: XCTestCase {
    private static let archiveID = "ray-webkit"

    /// Records `securitypolicyviolation` events, from before the page's first script runs.
    private static let violationRecorder = """
        window.__violations = [];
        document.addEventListener('securitypolicyviolation', function(e) {
          window.__violations.push({
            directive: e.effectiveDirective || e.violatedDirective || '', blocked: String(e.blockedURI || '')
          });
        });
        """

    private struct LoadedArticle {
        let webView: WKWebView
        let recorder: NavigationRecorder
        let url: URL
    }

    /// Opens the fixture archive, makes an article web view like the full-page Library does and
    /// loads the Ray Charles article through `OfflineContentRules.whenReady`, waiting for it to finish.
    private func loadArticle() async throws -> LoadedArticle {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fixture = root.appendingPathComponent("fixtures/wikipedia_en_ray-charles_mini.zim")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: fixture.path), "fixture missing")
        try AlmanacZimLibrary.shared().openPath(fixture.path, archiveID: Self.archiveID)
        let archive = try XCTUnwrap(AlmanacZimLibrary.shared().archive(withID: Self.archiveID))
        let path = try XCTUnwrap(archive.article(named: "Ray_Charles")?.path ?? archive.mainPagePath(), "no article to load")
        let url = try XCTUnwrap(ZimSchemeHandler.url(archiveID: Self.archiveID, path: path))

        OfflineContentRules.prepare()
        let webView = ArticleRenderer.makeWebView(mode: .page)
        // Not in a window: keep it loading and drawing as the UI tour does.
        webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        webView.configuration.userContentController.addUserScript(
            WKUserScript(source: Self.violationRecorder, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let recorder = NavigationRecorder()
        webView.navigationDelegate = recorder

        let started = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            OfflineContentRules.whenReady(
                load: {
                    webView.load(URLRequest(url: url))
                    continuation.resume(returning: true)
                },
                blocked: { continuation.resume(returning: false) })
        }
        XCTAssertTrue(started, "the offline content rules didn't compile, so the article wasn't loaded")

        let finished = await waitUntil(.seconds(20)) { recorder.finished || recorder.failure != nil }
        if let failure = recorder.failure { XCTFail("the article didn't load: \(failure)") }
        XCTAssertTrue(finished, "the article didn't finish loading within 20 s")
        let complete = await waitUntilJS(webView, "document.readyState === 'complete'", timeout: .seconds(10))
        XCTAssertTrue(complete, "document.readyState never reached complete")
        return LoadedArticle(webView: webView, recorder: recorder, url: url)
    }

    // MARK: The article works under the policy

    func testArticleRendersUnderThePolicy() async throws {
        let article = try await loadArticle()
        let web = article.webView

        let text = await web.evaluateString("String(document.body ? document.body.innerText.length : 0)", timeout: .seconds(5))
        XCTAssertGreaterThan(Int(text ?? "") ?? 0, 200, "the article has no text")
        let heading = await web.evaluateString("String(!!document.querySelector('h1, h2'))", timeout: .seconds(5))
        XCTAssertEqual(heading, "true", "the article has no h1 or h2")

        // The app's style script (a user script) ran and its inline <style> applied.
        let styled = await web.evaluateString(
            """
            String(typeof window.almanacAttribution === 'function'
              && typeof window.almanacPage === 'object'
              && Array.prototype.some.call(document.querySelectorAll('style'), function(s) {
                   return s.textContent.indexOf('footer.almanac-attribution') >= 0 && s.sheet && s.sheet.cssRules.length > 0;
                 })
              && getComputedStyle(document.body).fontSize === '15px')
            """, timeout: .seconds(5))
        XCTAssertEqual(styled, "true", "the app's article styles didn't apply")

        // 'unsafe-eval' and 'unsafe-inline' still work, as real Wikipedia and Kiwix pages need.
        let evaluated = await web.evaluateString("String(eval('1+1') === 2)", timeout: .seconds(5))
        XCTAssertEqual(evaluated, "true", "eval is blocked")
        let inline = await web.evaluateString(
            """
            (function() {
              var s = document.createElement('script');
              s.textContent = 'window.__inlineRan = 40 + 2;';
              document.body.appendChild(s);
              return String(window.__inlineRan);
            })()
            """, timeout: .seconds(5))
        XCTAssertEqual(inline, "42", "an inline script didn't run")

        // Nothing the article needs was refused. (Links or resources pointing at the web would be
        // refused by design; those aren't counted as breakage.)
        try await Task.sleep(for: .seconds(1))
        let violations = try await violations(in: web)
        XCTAssertNotNil(violations.recorded, "the violation recorder user script didn't run")
        let broken = (violations.recorded ?? []).filter { !$0.blocked.lowercased().hasPrefix("http") }
        XCTAssertEqual(broken.map(\.description), [], "the policy refused something the article uses")
    }

    // MARK: The policy and the content rules keep the page offline

    func testWebRequestsFromThePageAreBlocked() async throws {
        let web = try await loadArticle().webView
        // no-cors: with the network reachable and nothing blocking, this would resolve (opaque).
        let fetched = await callAsync(
            web,
            """
            return await Promise.race([
              fetch('https://example.com/', { mode: 'no-cors', cache: 'no-store' })
                .then(function() { return 'loaded'; }, function() { return 'blocked'; }),
              new Promise(function(done) { setTimeout(function() { done('timeout'); }, 15000); }),
            ]);
            """)
        XCTAssertEqual(fetched, "blocked", "fetch to the web wasn't blocked")

        let image = await callAsync(
            web,
            """
            return await new Promise(function(done) {
              var img = new Image();
              img.onload = function() { done('loaded'); };
              img.onerror = function() { done('blocked'); };
              setTimeout(function() { done('timeout'); }, 15000);
              img.src = 'https://example.com/almanac-test.png?' + Date.now();
            });
            """)
        XCTAssertEqual(image, "blocked", "an image from the web wasn't blocked")
    }

    /// A directive only the policy enforces (the content rules don't know about it), checked
    /// without any network: so this fails if WebKit ignores the header on zim:// responses.
    func testPolicyHeaderIsEnforced() async throws {
        let web = try await loadArticle().webView
        let base = await web.evaluateString(
            """
            (function() {
              var b = document.createElement('base');
              b.href = 'https://example.com/';
              document.head.appendChild(b);
              return document.baseURI;
            })()
            """, timeout: .seconds(5))
        XCTAssertEqual(base.flatMap { URL(string: $0) }?.scheme, ZimSchemeHandler.scheme, "base-uri didn't hold: \(base ?? "nil")")

        // Violation events are queued, so give the report a moment.
        let reported = await waitUntilJS(
            web, "(window.__violations || []).some(function(v) { return v.directive === 'base-uri'; })", timeout: .seconds(5))
        let directives = (try await violations(in: web).recorded ?? []).map(\.directive)
        XCTAssertTrue(reported, "no base-uri violation reported; got \(directives)")
    }

    // MARK: Storage and navigation

    func testArticleStorageIsInMemoryOnly() async throws {
        let web = try await loadArticle().webView
        let stored = await web.evaluateString(
            """
            (function() {
              try {
                localStorage.setItem('almanac-test', '1');
                return localStorage.getItem('almanac-test') === '1' ? 'stored' : 'missing';
              } catch (e) { return 'refused: ' + e.name; }
            })()
            """, timeout: .seconds(5))
        XCTAssertNotNil(stored, "the page didn't answer")
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(web.configuration.websiteDataStore === ArticleRenderer.dataStore)
    }

    func testScriptCantSendThePageToTheWeb() async throws {
        let article = try await loadArticle()
        let web = article.webView
        _ = await web.evaluateString("location.href = 'https://example.com/almanac-test'; 'sent'", timeout: .seconds(5))
        let decided = await waitUntil(.seconds(5)) {
            article.recorder.decisions.contains { $0.url?.host == "example.com" }
        }
        XCTAssertTrue(decided, "the navigation delegate was never asked about the script's navigation")
        if let decision = article.recorder.decisions.first(where: { $0.url?.host == "example.com" }) {
            // A script, not a click: cancelled, and not handed to the browser.
            XCTAssertEqual(decision.decision, .cancel)
            XCTAssertNotEqual(decision.type, .linkActivated)
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(web.url?.scheme, ZimSchemeHandler.scheme, "the page left the archive: \(web.url?.absoluteString ?? "nil")")
        let expected = try XCTUnwrap(ArticleRenderer.article(from: article.url))
        XCTAssertTrue(ArticleRenderer.url(web.url, shows: expected.archiveID, expected.path), "\(web.url?.absoluteString ?? "nil")")
    }

    // MARK: Helpers

    private struct Violation: CustomStringConvertible {
        var directive: String
        var blocked: String
        var description: String { "\(directive) \(blocked)" }
    }

    /// What the recorder saw; `recorded` is nil when the recorder never ran.
    private func violations(in web: WKWebView) async throws -> (recorded: [Violation]?, json: String?) {
        let json = await web.evaluateString(
            "window.__violations ? JSON.stringify(window.__violations) : 'none'", timeout: .seconds(5))
        guard let json, json != "none", let data = json.data(using: .utf8),
            let items = try JSONSerialization.jsonObject(with: data) as? [[String: String]]
        else { return (nil, json) }
        return (items.map { Violation(directive: $0["directive"] ?? "", blocked: $0["blocked"] ?? "") }, json)
    }

    /// Runs an async function body in the page and returns its string result (nil on error).
    private func callAsync(_ web: WKWebView, _ body: String) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            web.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
                continuation.resume(returning: (try? result.get()) as? String)
            }
        }
    }

    private func waitUntilJS(_ web: WKWebView, _ condition: String, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await web.evaluateString("String(\(condition))", timeout: .seconds(2)) == "true" { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func waitUntil(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}

/// Answers navigation questions with the app's rule (`ExternalNavigationPolicy.decide`), without
/// opening anything: `.openExternally` is cancelled here as in the app, minus the browser.
@MainActor
private final class NavigationRecorder: NSObject, WKNavigationDelegate {
    struct Decision {
        var url: URL?
        var type: WKNavigationType
        var decision: ExternalNavigationPolicy.Decision
    }

    private(set) var finished = false
    private(set) var failure: Error?
    private(set) var decisions: [Decision] = []

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let url = action.request.url
        let decision = ExternalNavigationPolicy.decide(url: url, navigationType: action.navigationType)
        decisions.append(Decision(url: url, type: action.navigationType, decision: decision))
        decisionHandler(decision == .allow ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if !finished { failure = error }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !finished { failure = error }
    }
}
