import Foundation

enum SystemMemory {
    /// Lets the UI tour show the app as a Mac with this much memory sees it.
    nonisolated(unsafe) static var simulatedGB: Int?

    static var physicalBytes: UInt64 {
        simulatedGB.map { UInt64($0) << 30 } ?? ProcessInfo.processInfo.physicalMemory
    }

    static var totalGB: Int {
        Int((Double(physicalBytes) / 1_073_741_824.0).rounded())
    }

    /// Lets the UI tour show onboarding as a Mac with this much free space sees it.
    nonisolated(unsafe) static var simulatedFreeDiskBytes: Int64?

    /// Free space on the volume Almanac stores its data on, as macOS counts it for something
    /// the user asked for: it includes purgeable space macOS clears on demand, like Finder shows.
    static var freeDiskBytes: Int64 {
        if let simulatedFreeDiskBytes { return simulatedFreeDiskBytes }
        let root = AppPaths.root
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let v = values?.volumeAvailableCapacityForImportantUsage {
            return v
        }
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: root.path)
        return (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }

    static var isAppleSilicon: Bool {
        #if arch(arm64)
            true
        #else
            false
        #endif
    }
}
