import SwiftUI

enum AlmanacTheme {
    static let sidebarWidth: CGFloat = 260
    static let readerWidth: CGFloat = 380
    static let composerRadius: CGFloat = 14
    static let chipRadius: CGFloat = 999

    static let paper = Color("Paper", bundle: nil)
}

extension Color {
    static let almanacInk = Color.primary
    static let almanacMuted = Color.secondary
    static let almanacWash = Color(nsColor: .controlBackgroundColor)
    static let almanacSidebar = Color(nsColor: .windowBackgroundColor)
    static let almanacAccent = Color.accentColor
}

private struct AlmanacScreenshottingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var almanacScreenshotting: Bool {
        get { self[AlmanacScreenshottingKey.self] }
        set { self[AlmanacScreenshottingKey.self] = newValue }
    }
}
