import AppKit
import SwiftUI

/// Almanac design tokens: layout, color, type, radii and icon sizes. Views use these, never raw values.
enum DS {
    enum Layout {
        static let sidebarMin: CGFloat = 220
        static let sidebarIdeal: CGFloat = 260
        static let sidebarMax: CGFloat = 340
        static let readerMin: CGFloat = 360
        static let readerIdeal: CGFloat = 440
        static let readerMax: CGFloat = 640
        static let column: CGFloat = 768
        static let gutter: CGFloat = 24
        static let rowHeight: CGFloat = 32
    }

    /// Every corner radius in the app. Draw them with `.continuous` corners (SwiftUI's
    /// `style: .continuous`, AppKit's `cornerCurve = .continuous`) so they match macOS's squircle.
    /// Where shapes nest, the inner radius is the outer radius minus the padding between them.
    enum Radius {
        /// Thin vertical bars: quote and reasoning rules.
        static let bar: CGFloat = 1.5
        static let checkbox: CGFloat = 5
        /// Sidebar and settings rows, icon buttons, small icon tiles.
        static let row: CGFloat = 8
        /// Taller rows and fields: suggestions, Library results, the Library search field.
        static let rowLarge: CGFloat = 10
        static let card: CGFloat = 12
        static let palette: CGFloat = 16
        static let bubble: CGFloat = 18
        /// The Settings dialog's panel.
        static let dialog: CGFloat = 20
        /// The composer and the message editor; holds a 32 pt circle or capsule 10 pt in.
        static let composer: CGFloat = 26
        /// Rows inside the ⌘K palette's 8 pt inset.
        static let paletteRow = concentric(palette, inset: 8)

        static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat { max(outer - inset, 0) }
    }

    /// Icon layout boxes. The SF Symbol inside is set at about 7/8 of the box (`Icon`), so an
    /// `m` icon beside 13 pt text is a 14 pt symbol.
    enum IconSize {
        static let xs: CGFloat = 12
        static let s: CGFloat = 14
        static let m: CGFloat = 16
        static let l: CGFloat = 18
        static let xl: CGFloat = 20
    }

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
        static let huge: CGFloat = 48
    }

    enum Font {
        static let display = SwiftUI.Font.system(size: 28, weight: .regular)
        static let title = SwiftUI.Font.system(size: 22, weight: .semibold)
        static let headline = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 15)
        static let callout = SwiftUI.Font.system(size: 14)
        static let calloutMedium = SwiftUI.Font.system(size: 14, weight: .medium)
        static let ui = SwiftUI.Font.system(size: 13)
        static let uiMedium = SwiftUI.Font.system(size: 13, weight: .medium)
        static let caption = SwiftUI.Font.system(size: 12)
        static let captionMedium = SwiftUI.Font.system(size: 12, weight: .medium)
        static let footnote = SwiftUI.Font.system(size: 11)
        static let mono = SwiftUI.Font.system(size: 13, design: .monospaced)
        static let bodyLineSpacing: CGFloat = 5
    }

    enum Color {
        static let surface = dynamic(light: 0xFFFFFF, dark: 0x212121)
        static let surfaceSecondary = dynamic(light: 0xF9F9F9, dark: 0x2A2A2A)
        static let bubble = dynamic(light: 0xF3F3F3, dark: 0x303030)
        static let composer = dynamic(light: 0xFFFFFF, dark: 0x303030)
        static let textPrimary = dynamic(light: 0x0D0D0D, dark: 0xECECEC)
        static let textSecondary = dynamic(light: 0x5D5D5D, dark: 0xB4B4B4)
        static let textTertiary = dynamic(light: 0x8F8F8F, dark: 0x8A8A8A)
        static let border = dynamic(light: 0x000000, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.15)
        static let borderLight = dynamic(light: 0x000000, lightAlpha: 0.05, dark: 0xFFFFFF, darkAlpha: 0.06)
        static let borderHeavy = dynamic(light: 0x000000, lightAlpha: 0.15, dark: 0xFFFFFF, darkAlpha: 0.22)
        static let hover = dynamic(light: 0x000000, lightAlpha: 0.05, dark: 0xFFFFFF, darkAlpha: 0.08)
        static let selected = dynamic(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.12)
        static let ink = dynamic(light: 0x0D0D0D, dark: 0xF9F9F9)
        static let onInk = dynamic(light: 0xFFFFFF, dark: 0x0D0D0D)
        static let inkDisabled = dynamic(light: 0xD7D7D7, dark: 0x4A4A4A)
        static let onInkDisabled = dynamic(light: 0xFFFFFF, dark: 0x2A2A2A)
        static let danger = dynamic(light: 0xD93025, dark: 0xFF6B6B)
        static let dangerSurface = dynamic(light: 0xD93025, lightAlpha: 0.06, dark: 0xFF6B6B, darkAlpha: 0.10)
        static let warning = dynamic(light: 0xE8A317, dark: 0xF5C04A)
        static let success = dynamic(light: 0x10A37F, dark: 0x19C37D)
        static let highlight = dynamic(light: 0xFFD60A, lightAlpha: 0.35, dark: 0xFFD60A, darkAlpha: 0.30)
        static let scrim = dynamic(light: 0x000000, lightAlpha: 0.18, dark: 0x000000, darkAlpha: 0.45)
        static let accent = SwiftUI.Color.accentColor

        static func dynamic(
            light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1
        ) -> SwiftUI.Color {
            SwiftUI.Color(
                nsColor: NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
                })
        }
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
    }
}
