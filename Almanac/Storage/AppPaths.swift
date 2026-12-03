import Foundation

enum AppPaths {
    /// `ALMANAC_DATA_ROOT` points the app at a separate data folder (used by the UI tour
    /// so screenshots never touch real threads or preferences).
    /// True inside the XCTest host app.
    static let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static let root: URL = {
        let url: URL
        if let override = ProcessInfo.processInfo.environment["ALMANAC_DATA_ROOT"], !override.isEmpty {
            url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else if isTestHost {
            // Unit tests never touch the real Library, maps or chats.
            url = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-test-data", isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first!
            url = base.appendingPathComponent("Almanac", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        restrictToOwner(url)
        return url
    }()

    static var models: URL { dir(root.appendingPathComponent("models", isDirectory: true)) }
    static var library: URL { dir(root.appendingPathComponent("library", isDirectory: true)) }
    static var data: URL {
        let url = dir(root.appendingPathComponent("data", isDirectory: true))
        _ = dataRestricted
        return url
    }
    static var downloads: URL { dir(root.appendingPathComponent("downloads", isDirectory: true)) }
    static var cache: URL { dir(root.appendingPathComponent("cache", isDirectory: true)) }
    /// Photos attached to chats, one folder per thread (`AttachmentStore`).
    static var attachments: URL {
        let url = dir(root.appendingPathComponent("attachments", isDirectory: true))
        _ = attachmentsRestricted
        return url
    }
    /// Almanac's copies of the user's own files (My files), readable only by this user.
    static var myFiles: URL { ownerOnlyDir(root.appendingPathComponent("my-files", isDirectory: true)) }
    /// Pages of My files drawn as pictures, for the model to look at.
    static var myFilesPages: URL { ownerOnlyDir(cache.appendingPathComponent("my-files-pages", isDirectory: true)) }

    static var database: URL { data.appendingPathComponent("threads.sqlite") }
    static var preferences: URL { data.appendingPathComponent("preferences.json") }
    static var cachedCatalog: URL { cache.appendingPathComponent("catalog.json") }

    /// Chats, memory and preferences: once per launch, after `data` has made the folder.
    private static let dataRestricted: Bool = restrictToOwner(root.appendingPathComponent("data", isDirectory: true))
    private static let attachmentsRestricted: Bool = restrictToOwner(root.appendingPathComponent("attachments", isDirectory: true))

    /// Makes a folder readable only by this user (0700). Never fails: one it can't change stays as
    /// it is. Leaves the files inside alone.
    @discardableResult
    static func restrictToOwner(_ url: URL) -> Bool {
        (try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)) != nil
    }

    private static func ownerOnlyDir(_ url: URL) -> URL {
        let made = dir(url)
        restrictToOwner(made)
        return made
    }

    private static func dir(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }
}
