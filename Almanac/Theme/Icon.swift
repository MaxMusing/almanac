import SwiftUI

/// Every icon in Almanac is a Phosphor icon (phosphoricons.com, MIT), bundled as a vector
/// template image by `Scripts/phosphor-icons.sh`. Use `Icon` rather than SF Symbols.
///
/// Regular is the default weight. Use `.fill` for selected or status states (stop, warnings),
/// and `.bold` below about 13 pt, where a regular stroke gets too thin to read.
struct Icon: View {
    enum Name: String, CaseIterable {
        case arrowCircleDown = "arrow-circle-down"
        case arrowClockwise = "arrow-clockwise"
        case arrowUp = "arrow-up"
        case bandaids = "bandaids"
        case book = "book"
        case bookOpen = "book-open"
        case books = "books"
        case brain = "brain"
        case caretDown = "caret-down"
        case caretLeft = "caret-left"
        case caretRight = "caret-right"
        case caretUp = "caret-up"
        case chatCircle = "chat-circle"
        case chatText = "chat-text"
        case check = "check"
        case copy = "copy"
        case cpu = "cpu"
        case dotsThree = "dots-three"
        case drop = "drop"
        case fileText = "file-text"
        case gear = "gear-six"
        case hardDrive = "hard-drive"
        case listBullets = "list-bullets"
        case magnifyingGlass = "magnifying-glass"
        case mapPin = "map-pin"
        case mapTrifold = "map-trifold"
        case minus = "minus"
        case moonStars = "moon-stars"
        case notePencil = "note-pencil"
        case pencilSimple = "pencil-simple"
        case pencilSimpleLine = "pencil-simple-line"
        case plus = "plus"
        case pushPin = "push-pin"
        case shuffle = "shuffle"
        case stop = "stop"
        case trash = "trash"
        case warning = "warning"
        case warningCircle = "warning-circle"
        case wifiSlash = "wifi-slash"
        case x = "x"
        case xCircle = "x-circle"

        func asset(_ weight: Weight) -> String {
            switch weight {
            case .regular: "ph.\(rawValue)"
            case .bold: "ph.\(rawValue).bold"
            case .fill: "ph.\(rawValue).fill"
            }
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
        Image(icon: name, weight: weight)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension Image {
    /// The raw template image, for the few places that need an `Image` (toolbar items, labels).
    init(icon: Icon.Name, weight: Icon.Weight = .regular) {
        self.init(icon.asset(weight))
        self = self.renderingMode(.template)
    }
}
