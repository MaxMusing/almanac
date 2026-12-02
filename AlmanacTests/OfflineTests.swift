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
