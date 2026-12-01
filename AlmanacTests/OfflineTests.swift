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
