import Foundation

struct AppPreferences: Codable, Sendable {
    var onboardingComplete: Bool = false
    var activeModelID: String? = nil
    var activeModelPath: String? = nil
    var wikipediaChoice: String = "text"  // mini | text | images | test
    var autoUpdateLibrary: Bool = true
    var useTestWikipedia: Bool = false
    /// The Wikipedia language picked in onboarding (ISO 639-1); nil before then.
    var libraryLanguage: String? = nil
    /// Onboarding's downloads not yet finished, in the order they run (`LibraryQueue`); nil when
    /// there are none.
    var pendingLibrary: [LibraryQueue.Entry]? = nil
    /// The download speed this Mac usually gets, learned from real downloads (`DownloadActivity`);
    /// nil until something has downloaded for a while.
    var downloadSpeed: MeasuredSpeed? = nil
    /// When Almanac last asked Kiwix for newer Library editions (`LibraryUpdatePlanner`).
    var lastLibraryUpdateCheck: Date? = nil
    /// New editions whose update the user cancelled (file names): never started automatically again.
    var declinedLibraryUpdates: [String]? = nil
}

@MainActor
final class PreferencesStore: ObservableObject {
    static let shared = PreferencesStore()

    @Published var prefs: AppPreferences {
        didSet { save() }
    }

    init() {
        if let data = try? Data(contentsOf: AppPaths.preferences),
            let decoded = try? JSONDecoder().decode(AppPreferences.self, from: data)
        {
            prefs = decoded
        } else {
            prefs = AppPreferences()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(prefs) {
            try? data.write(to: AppPaths.preferences, options: .atomic)
        }
    }
}
