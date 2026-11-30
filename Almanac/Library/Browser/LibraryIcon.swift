import SwiftUI

/// Every icon the Library and Map screens use, in one place so the icon set can change in one edit.
enum LibraryIcon: String {
    case library = "books.vertical"
    case back = "chevron.left"
    case forward = "chevron.right"
    case search = "magnifyingglass"
    case clear = "xmark.circle.fill"
    case close = "xmark"
    case random = "shuffle"
    case contents = "list.bullet"
    case find = "text.magnifyingglass"
    case findPrevious = "chevron.up"
    case findNext = "chevron.down"
    case ask = "text.bubble"
    case article = "doc.text"
    case archive = "book.closed"
    case recent = "clock"
    case map = "map"
    case pin = "mappin"
    case place = "mappin.and.ellipse"
    case zoomIn = "plus"
    case zoomOut = "minus"
    case compass = "location.north.line"
    case download = "arrow.down.circle"
    case offline = "wifi.slash"
    case chevron = "chevron.right.circle"

    var name: String { rawValue }
    var image: Image { Image(systemName: rawValue) }
}
