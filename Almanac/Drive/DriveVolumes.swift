import AppKit
import Darwin
import Foundation

/// How a drive is formatted, from `statfs`'s `f_fstypename`.
enum DriveFileSystem: Equatable, Sendable {
    case apfs
    case hfs
    case exfat
    /// `msdos`: FAT32 (or FAT16), which can't hold a file of 4 GB or more.
    case fat32
    case other(String)

    init(typeName: String) {
        switch typeName.lowercased() {
        case "apfs": self = .apfs
        case "hfs": self = .hfs
        case "exfat": self = .exfat
        case "msdos": self = .fat32
        default: self = .other(typeName)
        }
    }

    /// The name Disk Utility uses.
    var name: String {
        switch self {
        case .apfs: "APFS"
        case .hfs: "Mac OS Extended"
        case .exfat: "exFAT"
        case .fat32: "FAT32"
        case .other(let type): type.isEmpty ? "an unknown format" : type
        }
    }

    /// Formats that hold files of any size Almanac needs.
    var holdsLargeFiles: Bool {
        switch self {
        case .apfs, .hfs, .exfat: true
        case .fat32, .other: false
        }
    }
}

/// A mounted volume, as far as copying to it is concerned.
struct DriveVolume: Equatable, Identifiable, Sendable {
    /// Where it's mounted (`/Volumes/<name>`, or `/` for this Mac's own disk).
    var mountPoint: URL
    var name: String
    var fileSystem: DriveFileSystem
    var freeBytes: Int64
    var isReadOnly: Bool
    /// The volume macOS started from.
    var isRootFileSystem: Bool

    var id: String { mountPoint.path }
}

/// Reads volume information, so tests can fake drives without touching real ones.
protocol DriveVolumeInspecting: Sendable {
    /// The volume `url` is on.
    func volume(containing url: URL) throws -> DriveVolume
    /// Volumes mounted at `/Volumes/<name>`, top level only.
    func mountedVolumes() -> [DriveVolume]
}

/// The real volumes, from `statfs`.
struct SystemDriveVolumes: DriveVolumeInspecting {
    func volume(containing url: URL) throws -> DriveVolume {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let type = Self.string(&info.f_fstypename)
        let mountPath = Self.string(&info.f_mntonname)
        let mountPoint = URL(fileURLWithPath: mountPath, isDirectory: true)
        let name =
            (try? mountPoint.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName)
            ?? (mountPath == "/" ? "Macintosh HD" : mountPoint.lastPathComponent)
        let free = Int64(clamping: UInt64(info.f_bavail).multipliedReportingOverflow(by: UInt64(info.f_bsize)).partialValue)
        return DriveVolume(
            mountPoint: mountPoint, name: name, fileSystem: DriveFileSystem(typeName: type), freeBytes: free,
            isReadOnly: info.f_flags & UInt32(MNT_RDONLY) != 0, isRootFileSystem: info.f_flags & UInt32(MNT_ROOTFS) != 0)
    }

    func mountedVolumes() -> [DriveVolume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return urls.filter { DriveLocator.isTopLevelVolume($0) }.compactMap { try? volume(containing: $0) }
            .filter { DriveLocator.isTopLevelVolume($0.mountPoint) }
    }

    private static func string<T>(_ tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}

// MARK: - Can Almanac copy here?

enum DriveTargetProblem: Error, Equatable {
    case fat32
    case unsupported(String)
    case thisMac
    case readOnly

    var message: String {
        switch self {
        case .fat32:
            "This drive is formatted as FAT32, which can't hold files of 4 GB or more, and Almanac's models and Library are bigger. "
                + "Reformat it as exFAT or APFS in Disk Utility (that erases it), then try again."
        case .unsupported(let name):
            "Almanac can't copy to a drive formatted as \(name). Use a drive formatted as exFAT, APFS or Mac OS Extended."
        case .thisMac:
            "That's on this Mac's own disk. Choose an external drive."
        case .readOnly:
            "This drive can't be written to. Check that it isn't locked, or choose another drive."
        }
    }
}

enum DriveTarget {
    /// Why Almanac won't copy to `volume`, or nil when it can: an external or second volume,
    /// writable, formatted as APFS, Mac OS Extended or exFAT. Never the volume macOS started from
    /// or the one Almanac keeps its own data on.
    static func problem(with volume: DriveVolume, dataVolume: DriveVolume?) -> DriveTargetProblem? {
        if volume.isRootFileSystem || volume.mountPoint.standardizedFileURL == dataVolume?.mountPoint.standardizedFileURL {
            return .thisMac
        }
        switch volume.fileSystem {
        case .fat32: return .fat32
        case .other: return .unsupported(volume.fileSystem.name)
        case .apfs, .hfs, .exfat: break
        }
        if volume.isReadOnly { return .readOnly }
        return nil
    }
}

// MARK: - Finding Almanac drives

/// Where an Almanac drive keeps its Library. Only two fixed places in a folder are ever looked
/// at, and on mounted volumes only `/Volumes/<name>` itself: no disk is ever searched.
enum DriveLocator {
    static let driveFolderName = "Almanac Drive"
    static let libraryFolderName = "Almanac Library"
    static let readMeName = "READ ME.txt"

    /// The `Almanac Library` folder of a drive at `folder` (a volume, or a folder the user chose):
    /// `<folder>/Almanac Drive/Almanac Library` or `<folder>/Almanac Library`, when it holds a
    /// finished manifest and nothing on the way is a symbolic link.
    static func libraryFolder(in folder: URL) -> URL? {
        let candidates = [[driveFolderName, libraryFolderName], [libraryFolderName]]
        for parts in candidates {
            guard (try? DriveFileCheck.regularFile(at: parts + [DriveManifest.fileName], under: folder)) != nil else { continue }
            return parts.reduce(folder) { $0.appendingPathComponent($1, isDirectory: true) }
        }
        return nil
    }

    /// `/Volumes/<name>`, nothing deeper.
    static func isTopLevelVolume(_ url: URL) -> Bool {
        let parts = url.standardizedFileURL.pathComponents
        return parts.count == 3 && parts[0] == "/" && parts[1] == "Volumes"
    }
}

/// An Almanac drive that is plugged in.
struct FoundDrive: Equatable, Identifiable, Sendable {
    var name: String
    var libraryFolder: URL
    var id: String { libraryFolder.path }
}

/// Notices Almanac drives as they're plugged in and out (`NSWorkspace` mount notifications),
/// looking only at `DriveLocator`'s two places on each `/Volumes/<name>`. One lives as long as
/// the app (on `AppState`), so its observers are never removed.
@MainActor
final class DriveWatcher: ObservableObject {
    @Published private(set) var found: [FoundDrive] = []
    private let volumes: any DriveVolumeInspecting
    private let center: NotificationCenter
    private var observers: [any NSObjectProtocol] = []
    private var scan: Task<Void, Never>?

    init(volumes: any DriveVolumeInspecting = SystemDriveVolumes(), center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.volumes = volumes
        self.center = center
    }

    /// Starts watching (once) and looks now.
    func start() {
        if observers.isEmpty {
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
                observers.append(
                    center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.refresh() }
                    })
            }
        }
        refresh()
    }

    func refresh() {
        scan?.cancel()
        let volumes = volumes
        scan = Task { [weak self] in
            let drives = await Task.detached(priority: .utility) { Self.find(on: volumes.mountedVolumes()) }.value
            guard !Task.isCancelled, let self else { return }
            if self.found != drives { self.found = drives }
        }
    }

    /// Waits for the scan in flight, for tests.
    func settle() async { await scan?.value }

    nonisolated static func find(on volumes: [DriveVolume]) -> [FoundDrive] {
        volumes.compactMap { volume in
            DriveLocator.libraryFolder(in: volume.mountPoint).map { FoundDrive(name: volume.name, libraryFolder: $0) }
        }
    }
}
