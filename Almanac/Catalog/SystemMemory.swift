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

    static var freeDiskBytes: Int64 {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let v = values?.volumeAvailableCapacityForImportantUsage {
            return v
        }
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: home.path)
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
