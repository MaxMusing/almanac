import Foundation

enum SystemMemory {
    static var totalGB: Int {
        let bytes = ProcessInfo.processInfo.physicalMemory
        return Int((Double(bytes) / 1_073_741_824.0).rounded())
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
