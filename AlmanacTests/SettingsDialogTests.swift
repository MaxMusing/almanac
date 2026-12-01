import AppKit
import XCTest

@testable import Almanac

/// The Settings dialog's routing, its fit in small windows, and the keys that close it.
@MainActor
final class SettingsDialogTests: XCTestCase {
    func testOpensAtASectionOrWhereItWasLeft() {
        var dialog = SettingsDialog()
        XCTAssertFalse(dialog.isOpen)
        dialog.open()
        XCTAssertTrue(dialog.isOpen)
        XCTAssertEqual(dialog.section, .models, "first open starts at Models")

        dialog.select(.maps)
        dialog.close()
        XCTAssertFalse(dialog.isOpen)
        dialog.open()
        XCTAssertEqual(dialog.section, .maps, "⌘, comes back to the last section")

        dialog.open(.memory)
        XCTAssertEqual(dialog.section, .memory, "a link opens its own section")
        XCTAssertEqual(dialog.title, "Memory")
    }

    func testAcknowledgementsIsAPageUnderAbout() {
        var dialog = SettingsDialog()
        dialog.open(.acknowledgements)
        XCTAssertTrue(dialog.isOpen)
        XCTAssertEqual(dialog.section, .about)
        XCTAssertEqual(dialog.page, .acknowledgements)
        XCTAssertEqual(dialog.title, "Acknowledgements")

        dialog.back()
        XCTAssertNil(dialog.page)
        XCTAssertEqual(dialog.section, .about)
        XCTAssertEqual(dialog.title, "About")

        dialog.open(.acknowledgements)
        dialog.select(.updates)
        XCTAssertNil(dialog.page, "another section leaves the page")

        dialog.open(.acknowledgements)
        dialog.close()
        dialog.open()
        XCTAssertEqual(dialog.section, .about)
        XCTAssertNil(dialog.page, "reopening shows the section, not the page")

        dialog.open(.acknowledgements)
        dialog.open(.models)
        XCTAssertNil(dialog.page)
    }

    func testEverySectionHasATitleAndIcon() {
        XCTAssertEqual(SettingsSection.allCases.map(\.title), ["Models", "Library", "Maps", "Memory", "Updates", "About"])
        XCTAssertEqual(Set(SettingsSection.allCases.map(\.icon)).count, SettingsSection.allCases.count)
    }

    func testPanelFitsTheWindow() {
        let roomy = SettingsDialog.panelSize(in: CGSize(width: 1280, height: 780))
        XCTAssertEqual(roomy, SettingsDialog.idealSize)

        // The smallest main window (760 × 560) less a toolbar: margins all round, no overflow.
        let small = CGSize(width: 760, height: 508)
        let fitted = SettingsDialog.panelSize(in: small)
        XCTAssertEqual(fitted.width, small.width - 2 * SettingsDialog.margin)
        XCTAssertEqual(fitted.height, small.height - 2 * SettingsDialog.margin)
        XCTAssertGreaterThan(fitted.width, SettingsDialog.sidebarWidth + 300, "room for the sidebar and content")

        let tiny = SettingsDialog.panelSize(in: CGSize(width: 100, height: 100))
        XCTAssertEqual(tiny, SettingsDialog.minimumSize)
    }

    func testKeysThatCloseTheDialog() {
        XCTAssertEqual(DialogKey(keyCode: DialogKey.escape, modifiers: [], characters: "\u{1b}").action, .close)
        XCTAssertEqual(DialogKey(keyCode: 13, modifiers: .command, characters: "w").action, .close)
        XCTAssertEqual(DialogKey(keyCode: 13, modifiers: [.command, .capsLock], characters: "W").action, .close)
        XCTAssertNil(DialogKey(keyCode: 13, modifiers: [.command, .shift], characters: "w").action, "⇧⌘W isn't Close")
        XCTAssertNil(DialogKey(keyCode: 13, modifiers: [], characters: "w").action, "typing a w")
        XCTAssertNil(DialogKey(keyCode: DialogKey.escape, modifiers: .command, characters: "\u{1b}").action)
        XCTAssertEqual(DialogKey(keyCode: DialogKey.tab, modifiers: [], characters: "\t").action, .tab(backwards: false))
        XCTAssertEqual(DialogKey(keyCode: DialogKey.tab, modifiers: .shift, characters: "\t").action, .tab(backwards: true))
        XCTAssertNil(DialogKey(keyCode: DialogKey.tab, modifiers: .control, characters: "\t").action)
    }
}
