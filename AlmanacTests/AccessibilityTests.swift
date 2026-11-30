import XCTest

@testable import Almanac

@MainActor
final class AccessibilityTests: XCTestCase {
    func testIconButtonsAreNamedWithoutTheirShortcut() {
        XCTAssertEqual(IconButton.spoken("Previous (⇧⌘G)"), "Previous")
        XCTAssertEqual(IconButton.spoken("Close"), "Close")
        XCTAssertEqual(IconButton.spoken("Open (beta) now"), "Open (beta) now")
    }
}
