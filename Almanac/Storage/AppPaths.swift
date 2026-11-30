import Foundation

enum AppPaths {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let url = base.appendingPathComponent("Almanac", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var models: URL { dir(root.appendingPathComponent("models", isDirectory: true)) }
    static var library: URL { dir(root.appendingPathComponent("library", isDirectory: true)) }
    static var data: URL { dir(root.appendingPathComponent("data", isDirectory: true)) }
    static var downloads: URL { dir(root.appendingPathComponent("downloads", isDirectory: true)) }
    static var cache: URL { dir(root.appendingPathComponent("cache", isDirectory: true)) }

    static var database: URL { data.appendingPathComponent("threads.sqlite") }
    static var preferences: URL { data.appendingPathComponent("preferences.json") }
    static var cachedCatalog: URL { cache.appendingPathComponent("catalog.json") }

    private static func dir(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
