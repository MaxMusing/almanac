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
        case atom = "atom"
        case backpack = "backpack"
        case bandage = "bandage"
        case bed = "bed.double"
        case bird = "bird"
        case bolt = "bolt"
        case book = "book"
        case brain = "brain"
        case buildings = "building.2"
        case caretDown = "chevron.down"
        case caretLeft = "chevron.left"
        case caretRight = "chevron.right"
        case caretUp = "chevron.up"
        case carrot = "carrot"
        case cart = "cart"
        case chatCircle = "bubble.left"
        case chatText = "text.bubble"
        case check = "checkmark"
        case clock = "clock"
        case columns = "building.columns"
        case copy = "doc.on.doc"
        case cpu = "cpu"
        case crossCase = "cross.case"
        case crown = "crown"
        case dotsThree = "ellipsis"
        case drop = "drop"
        case externalDrive = "externaldrive"
        case ferry = "ferry"
        case figureWalk = "figure.walk"
        case fileText = "doc.text"
        case findInText = "text.magnifyingglass"
        case fish = "fish"
        case flag = "flag"
        case flame = "flame"
        case forkKnife = "fork.knife"
        case fuelpump = "fuelpump"
        case gear = "gearshape"
        case globe = "globe"
        case globeAmericas = "globe.americas"
        case globeAsia = "globe.asia.australia"
        case hardDrive = "internaldrive"
        case heart = "heart"
        case hexagon = "hexagon"
        case home = "house"
        case info = "info.circle"
        case lasso = "lasso"
        case leaf = "leaf"
        case library = "books.vertical"
        case lungs = "lungs"
        case magnifyingGlass = "magnifyingglass"
        case map = "map"
        case mappin = "mappin"
        case minus = "minus"
        case moonStars = "moon.stars"
        case mountain = "mountain.2"
        case north = "location.north"
        case notePencil = "square.and.pencil"
        case pause = "pause"
        case pencil = "pencil"
        case photo = "photo"
        case pills = "pills"
        case plus = "plus"
        case pin = "pin"
        case play = "play"
        case pyramid = "pyramid"
        case refrigerator = "refrigerator"
        case road = "road.lanes"
        case sailboat = "sailboat"
        case scroll = "scroll"
        case shield = "shield"
        case shuffle = "shuffle"
        case snowflake = "snowflake"
        case sparkles = "sparkles"
        case stethoscope = "stethoscope"
        case stop = "stop"
        case sun = "sun.max"
        case tent = "tent"
        case thermometer = "thermometer.medium"
        case toilet = "toilet"
        case tornado = "tornado"
        case trash = "trash"
        case warning = "exclamationmark.triangle"
        case warningCircle = "exclamationmark.circle"
        case waves = "water.waves"
        case wifiSlash = "wifi.slash"
        case wrench = "wrench.and.screwdriver"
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
