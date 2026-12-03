import Foundation
import Network
import os

/// Whether this Mac is online, so downloads wait for a connection instead of failing.
final class NetworkMonitor: @unchecked Sendable {
    static let shared = NetworkMonitor()

    private let monitor = NWPathMonitor()
    private let online = OSAllocatedUnfairLock(initialState: true)
    private let metered = OSAllocatedUnfairLock(initialState: false)

    init() {
        let state = online
        let cost = metered
        monitor.pathUpdateHandler = { path in
            state.withLock { $0 = path.status == .satisfied }
            cost.withLock { $0 = path.isExpensive || path.isConstrained }
        }
        monitor.start(queue: DispatchQueue(label: "io.github.maxmusing.almanac.network", qos: .utility))
    }

    var isOnline: Bool { online.withLock { $0 } }

    /// A personal hotspot, a cellular connection or Low Data Mode: Library updates wait for another.
    var isMetered: Bool { metered.withLock { $0 } }

    /// Waits `seconds` of online time before a retry, or less when the connection comes back after
    /// being lost. Throws when the task is cancelled (paused).
    func waitBeforeRetry(seconds: Double) async throws {
        var waited = 0.0
        var wentOffline = !isOnline
        while true {
            try await Task.sleep(for: .milliseconds(500))
            if isOnline {
                if wentOffline {
                    // Give the new connection a moment to settle (DNS, Wi-Fi login).
                    try await Task.sleep(for: .seconds(1))
                    return
                }
                waited += 0.5
                if waited >= seconds { return }
            } else {
                wentOffline = true
            }
        }
    }

    /// Seconds before retry number `attempt` (1, 2, …): 2, 4, 8, 16, 32, then 60.
    static func backoff(attempt: Int) -> Double {
        min(60, pow(2, Double(max(1, attempt))))
    }
}
