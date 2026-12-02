import WebKit
import XCTest

@testable import Almanac

/// Library pages and maps must never reach the network.
@MainActor
final class OfflineTests: XCTestCase {
    func testRulesBlockEveryWebScheme() throws {
        let data = try XCTUnwrap(OfflineContentRules.json.data(using: .utf8))
        let rules = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: [String: String]]])
        let filters = rules.compactMap { $0["trigger"]?["url-filter"] }
        XCTAssertEqual(filters, ["^https?://", "^wss?://", "^ftp://"])
        XCTAssertTrue(rules.allSatisfy { $0["action"]?["type"] == "block" })

        for url in ["https://upload.wikimedia.org/a.png", "http://example.com/", "wss://example.com/s", "ftp://example.com/f"] {
            XCTAssertTrue(filters.contains { url.range(of: $0, options: .regularExpression) != nil }, url)
        }
        for url in ["zim://content/wiki/A/Earth", "almanac-map://app/page/map.html", "data:image/png;base64,AA", "blob:zim://x"] {
            XCTAssertFalse(filters.contains { url.range(of: $0, options: .regularExpression) != nil }, url)
        }
    }

    func testRulesCompile() async throws {
        let id = "io.github.maxmusing.almanac.tests.offline"
        let list: WKContentRuleList? = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: id, encodedContentRuleList: OfflineContentRules.json)
        XCTAssertEqual(list?.identifier, id)
        try? await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: id)
    }

    // MARK: Content Security Policy on zim:// pages

    func testPolicyKeepsPagesInTheArchive() {
        let policy = ZimSchemeHandler.contentSecurityPolicy
        XCTAssertEqual(
            policy.components(separatedBy: "; "),
            [
                "default-src zim: data: blob: 'unsafe-inline' 'unsafe-eval'", "connect-src zim: data: blob:",
                "img-src zim: data: blob:", "media-src zim: data: blob:", "font-src zim: data:", "frame-src zim:",
                "object-src 'none'", "base-uri zim:", "form-action 'none'",
            ])
        XCTAssertFalse(policy.lowercased().contains("http"))
        XCTAssertFalse(policy.contains("*"))
        XCTAssertFalse(policy.contains("'self'"))
    }

    func testZimResponseHeaders() {
        let policy = ZimSchemeHandler.contentSecurityPolicy
        XCTAssertEqual(
            ZimSchemeHandler.responseHeaders(mime: "text/html", length: 12),
            ["Content-Type": "text/html; charset=utf-8", "Content-Length": "12", "Content-Security-Policy": policy])
        XCTAssertEqual(
            ZimSchemeHandler.responseHeaders(mime: "application/xhtml+xml", length: 3),
            ["Content-Type": "application/xhtml+xml", "Content-Length": "3", "Content-Security-Policy": policy])
        XCTAssertEqual(
            ZimSchemeHandler.responseHeaders(mime: "image/svg+xml", length: 3),
            ["Content-Type": "image/svg+xml", "Content-Length": "3", "Content-Security-Policy": policy])
        // Subresources: the same charset rule as before (text and scripts are UTF-8), no policy.
        XCTAssertEqual(
            ZimSchemeHandler.responseHeaders(mime: "text/css", length: 5), ["Content-Type": "text/css; charset=utf-8", "Content-Length": "5"])
        XCTAssertEqual(
            ZimSchemeHandler.responseHeaders(mime: "application/javascript", length: 5),
            ["Content-Type": "application/javascript; charset=utf-8", "Content-Length": "5"])
        XCTAssertEqual(
            ZimSchemeHandler.responseHeaders(mime: "image/png", length: 7), ["Content-Type": "image/png", "Content-Length": "7"])
        XCTAssertEqual(
            ZimSchemeHandler.responseHeaders(mime: "application/json", length: 0), ["Content-Type": "application/json", "Content-Length": "0"])
    }

    // MARK: Article loads wait for the rules

    func testGateCompilesOnceForEveryWaiter() async {
        var compiles = 0
        var readied: [String] = []
        let gate = RuleListGate<String>(
            compile: {
                compiles += 1
                return "rules"
            },
            discard: { XCTFail("nothing to discard") },
            ready: { readied.append($0) })
        gate.start()
        async let first = gate.wait()
        async let second = gate.wait()
        let results = await [first, second]
        XCTAssertEqual(results, ["rules", "rules"])
        XCTAssertEqual(compiles, 1)
        XCTAssertEqual(readied, ["rules"])
        // Instant once compiled.
        let again = await gate.wait()
        XCTAssertEqual(again, "rules")
        XCTAssertEqual(gate.value, "rules")
        XCTAssertFalse(gate.failed)
    }

    func testGateRetriesOnceAfterDiscardingTheCachedRules() async {
        var steps: [String] = []
        let gate = RuleListGate<String>(
            compile: {
                steps.append("compile")
                if steps.count == 1 { throw CocoaError(.fileReadCorruptFile) }
                return "rules"
            },
            discard: { steps.append("discard") })
        let value = await gate.wait()
        XCTAssertEqual(value, "rules")
        XCTAssertEqual(steps, ["compile", "discard", "compile"])
    }

    func testGateBlocksAfterTwoFailuresAndTriesAgainLater() async {
        var attempts = 0
        var broken = true
        var readied = 0
        let gate = RuleListGate<String>(
            compile: {
                attempts += 1
                if broken { throw CocoaError(.fileReadCorruptFile) }
                return "rules"
            },
            discard: {},
            ready: { _ in readied += 1 })
        let blocked = await gate.wait()
        XCTAssertNil(blocked)
        XCTAssertTrue(gate.failed)
        XCTAssertNil(gate.value)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(readied, 0)

        broken = false
        let later = await gate.wait()
        XCTAssertEqual(later, "rules")
        XCTAssertFalse(gate.failed)
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(readied, 1)
    }

    func testOnlyClickedWebLinksOpenInTheBrowser() {
        let types: [WKNavigationType] = [.linkActivated, .formSubmitted, .backForward, .reload, .formResubmitted, .other]
        func decide(_ url: String, _ type: WKNavigationType) -> ExternalNavigationPolicy.Decision {
            ExternalNavigationPolicy.decide(url: URL(string: url), navigationType: type)
        }
        for url in ["https://en.wikipedia.org/wiki/Bird", "http://example.com/", "HTTPS://example.com/"] {
            XCTAssertEqual(decide(url, .linkActivated), .openExternally, url)
            // A page's script (location = …), a form, a reload: never sent to the browser.
            for type in types where type != .linkActivated {
                XCTAssertEqual(decide(url, type), .cancel, "\(url) \(type.rawValue)")
            }
        }
        // The app's own pages: article links, #sections, back and forward, reload, the app's own
        // loads (.other), the map page and about:blank.
        for url in [
            "zim://content/wiki/A/Bird", "zim://content/wiki/A/Bird#Flight", "almanac-map://app/page/map.html",
            "about:blank", "about:srcdoc",
        ] {
            for type in types {
                XCTAssertEqual(decide(url, type), .allow, "\(url) \(type.rawValue)")
            }
        }
        for url in [
            "file:///etc/passwd", "data:text/html,<p>x", "javascript:alert(1)", "blob:zim://content/x", "mailto:a@example.org",
            "ssh://host.example", "x-apple.systempreferences:com.apple.preference", "ftp://example.com/f", "almanac://tiles/1",
        ] {
            for type in types {
                XCTAssertEqual(decide(url, type), .cancel, "\(url) \(type.rawValue)")
            }
        }
        XCTAssertEqual(ExternalNavigationPolicy.decide(url: nil, navigationType: .other), .cancel)
    }

    /// The map's style (map.js + style.js), glyphs, sprites and tiles all come through the app's own scheme.
    func testMapPageLoadsNothingFromTheWeb() throws {
        let html = try String(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "map", withExtension: "html")), encoding: .utf8)
        XCTAssertNil(html.range(of: #"(src|href)\s*=\s*["']?(https?:)?//"#, options: .regularExpression), "map.html loads a remote file")

        let js = try ["map", "style"].map {
            try String(contentsOf: XCTUnwrap(Bundle.main.url(forResource: $0, withExtension: "js")), encoding: .utf8)
        }.joined(separator: "\n")
        for key in ["tiles:", "glyphs:", "sprite:"] {
            let lines = js.split(separator: "\n").filter { $0.contains(key) }
            XCTAssertFalse(lines.isEmpty, key)
            for line in lines {
                XCTAssertTrue(line.contains("'almanac://"), "\(key) \(line)")
                XCTAssertFalse(line.contains("http"), "\(key) \(line)")
            }
        }
        XCTAssertFalse(js.contains("addProtocol('http"))
    }
}
