import Foundation

/// Runs one piece of work per archive, a few at a time, and hands the results back in archive
/// order: a query pays for its slowest archives rather than the sum of all of them, and merging
/// the results gives exactly what searching one archive after another would.
struct ArchiveFanOut: Sendable {
    /// Most archives searched at once. Each search keeps a core busy and reads its own index
    /// from disk, so more than a handful only adds contention, and the model needs the rest.
    static let maxWidth = 6

    /// The default: as many at once as there are cores, up to `maxWidth`.
    static let standard = ArchiveFanOut(width: min(maxWidth, ProcessInfo.processInfo.activeProcessorCount))

    /// One after another on the calling thread, as search did before.
    static let serial = ArchiveFanOut(width: 1)

    /// How many pieces run at once; 1 or less runs them on the calling thread.
    let width: Int

    /// `work(i)` for every index below `count`, in index order. Blocks the calling thread until
    /// every piece that started is done. Once the calling task is cancelled (a newer query
    /// replaced it), pieces not yet started are skipped and their result is nil; running
    /// pieces finish.
    func map<T: Sendable>(_ count: Int, _ work: @escaping @Sendable (Int) -> T) -> [T?] {
        guard count > 0 else { return [] }
        let lanes = min(width, count)
        guard lanes > 1 else { return (0..<count).map { i -> T? in Task.isCancelled ? nil : work(i) } }
        let results = FanOutResults<T>(count: count)
        let lane = DispatchSemaphore(value: lanes)
        let group = DispatchGroup()
        // At the caller's priority: a semaphore doesn't lend it to the workers.
        let queue = DispatchQueue.global(qos: DispatchQoS.QoSClass(rawValue: qos_class_self()) ?? .userInitiated)
        for i in 0..<count {
            lane.wait()
            // Checked on the calling thread, which runs in the caller's task.
            guard !Task.isCancelled else {
                lane.signal()
                break
            }
            queue.async(group: group) {
                results[i] = work(i)
                lane.signal()
            }
        }
        group.wait()
        return results.values
    }
}

/// Per-index results written from worker threads. Every access holds the lock, and each index
/// is written by exactly one worker, so the class is Sendable despite its mutable array.
private final class FanOutResults<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T?]

    init(count: Int) { items = Array(repeating: nil, count: count) }

    subscript(i: Int) -> T? {
        get { lock.withLock { items[i] } }
        set { lock.withLock { items[i] = newValue } }
    }

    var values: [T?] { lock.withLock { items } }
}
