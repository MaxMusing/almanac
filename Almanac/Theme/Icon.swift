import SwiftUI

/// Every icon in Almanac is a native SF Symbol, named here so a typo fails a test instead of
/// drawing nothing. Use `Icon` (or `Image(icon:)` in toolbars and labels), not raw symbol names.
///
/// Regular is the default weight. Use `.fill` for status states (stop, warnings, clear), and
/// `.bold` below about 13 pt, where a regular stroke gets too thin to read.
struct Icon: View {
    enum Name: String, CaseIterable {
        case arrowCircleDown = "arrow.down.circle"
        case arrowClockwise = "arrow.clockwise"
        case arrowUp = "arrow.up"
        case bandage = "bandage"
        case book = "book"
        case brain = "brain"
        case caretDown = "chevron.down"
        case caretLeft = "chevron.left"
        case caretRight = "chevron.right"
        case caretUp = "chevron.up"
        case chatCircle = "bubble.left"
        case chatText = "text.bubble"
        case check = "checkmark"
        case copy = "doc.on.doc"
        case cpu = "cpu"
        case dotsThree = "ellipsis"
        case drop = "drop"
        case fileText = "doc.text"
        case findInText = "text.magnifyingglass"
        case gear = "gearshape"
        case hardDrive = "internaldrive"
        case home = "house"
        case info = "info.circle"
        case library = "books.vertical"
        case magnifyingGlass = "magnifyingglass"
        case map = "map"
        case minus = "minus"
        case moonStars = "moon.stars"
        case notePencil = "square.and.pencil"
        case pause = "pause"
        case pencil = "pencil"
        case plus = "plus"
        case pin = "pin"
        case play = "play"
        case shuffle = "shuffle"
        case stop = "stop"
        case trash = "trash"
        case warning = "exclamationmark.triangle"
        case warningCircle = "exclamationmark.circle"
        case wifiSlash = "wifi.slash"
        case x = "xmark"
        case xCircle = "xmark.circle"

        func symbol(_ weight: Weight) -> String {
            weight == .fill ? "\(rawValue).fill" : rawValue
        }
    }

    enum Weight { case regular, bold, fill }

    let name: Name
    var size: CGFloat
    var weight: Weight

    init(_ name: Name, size: CGFloat = DS.IconSize.m, weight: Weight = .regular) {
        self.name = name
        self.size = size
        self.weight = weight
    }

    var body: some View {
        // `size` is the layout box; the glyph is set a little smaller, as AppKit draws symbols in a
        // control of that size, so the stroke weight matches the 13 pt text beside it.
        Image(icon: name, weight: weight)
            .font(.system(size: (size * 0.875).rounded(), weight: weight == .bold ? .semibold : .regular))
            .imageScale(.medium)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension Image {
    /// The bare symbol, for the places that size it themselves (toolbar items, labels).
    init(icon: Icon.Name, weight: Icon.Weight = .regular) {
        self.init(systemName: icon.symbol(weight))
    }
}
