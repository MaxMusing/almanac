import Foundation

/// Turns download progress into a calm "About 12 min left": the speed is an exponential moving
/// average over several seconds, the estimate is rounded more coarsely as it grows, the label
/// changes at most every two seconds, and it only moves once the estimate is clearly past the
/// halfway point to a new value, so it never flickers between two.
struct DownloadETA {
    /// Seconds of history the speed average mostly reflects.
    static let smoothing: TimeInterval = 8
    /// The first seconds use the plain average speed and show no estimate yet.
    static let warmUp: TimeInterval = 3
    static let minimumInterval: TimeInterval = 2
    /// How far past the rounding boundary (in steps) the estimate must go before the label moves.
    static let hysteresis = 0.75

    private(set) var bytesPerSecond: Double = 0
    private(set) var label: String?
    private var firstSample: (date: Date, bytes: Int64)?
    private var lastSample: (date: Date, bytes: Int64)?
    private var shown: (seconds: Double, at: Date)?
    private var warm = false

    /// The smoothed speed once past the warm-up, for learning this Mac's usual speed
    /// (`MeasuredSpeed`); nil before then and after `restartSampling` until it's warm again.
    var measuredBytesPerSecond: Double? {
        warm && bytesPerSecond.isFinite && bytesPerSecond > 0 ? bytesPerSecond : nil
    }

    /// Starts measuring speed afresh, e.g. when the set of downloads changes. Keeps the label.
    mutating func restartSampling() {
        firstSample = nil
        lastSample = nil
        warm = false
    }

    /// Feeds the bytes downloaded so far. Call it on every progress update.
    mutating func sample(downloaded: Int64, total: Int64, at now: Date) {
        guard let first = firstSample, let last = lastSample else {
            firstSample = (now, downloaded)
            lastSample = (now, downloaded)
            return
        }
        let dt = now.timeIntervalSince(last.date)
        guard dt >= 0.5 else { return }
        lastSample = (now, downloaded)
        let delta = downloaded - last.bytes
        guard delta >= 0 else { return }
        let elapsed = now.timeIntervalSince(first.date)
        if elapsed < Self.warmUp {
            bytesPerSecond = Double(downloaded - first.bytes) / elapsed
            return
        }
        warm = true
        let speed = Double(delta) / dt
        let weight = 1 - exp(-dt / Self.smoothing)
        bytesPerSecond = bytesPerSecond == 0 ? speed : bytesPerSecond + weight * (speed - bytesPerSecond)
        update(remaining: total - downloaded, at: now)
    }

    private mutating func update(remaining: Int64, at now: Date) {
        guard bytesPerSecond > 0, remaining > 0 else { return }
        let estimate = Double(remaining) / bytesPerSecond
        let rounded = Self.rounded(estimate)
        if let shown {
            guard now.timeIntervalSince(shown.at) >= Self.minimumInterval, rounded != shown.seconds else { return }
            let boundary = Self.step(for: shown.seconds) / 2
            guard abs(estimate - shown.seconds) >= boundary + Self.hysteresis * boundary else { return }
        }
        shown = (rounded, now)
        label = Self.text(forSeconds: rounded)
    }

    /// The rounding step for an estimate of this size.
    static func step(for seconds: Double) -> Double {
        switch seconds {
        case ..<(15 * 60): 60
        case ..<(60 * 60): 5 * 60
        case ..<(3 * 3600): 15 * 60
        case ..<(24 * 3600): 3600
        default: 24 * 3600
        }
    }

    /// Anything under a minute rounds to 30 s, which reads as "Less than a minute left".
    static func rounded(_ seconds: Double) -> Double {
        if seconds < 60 { return 30 }
        let step = step(for: seconds)
        return max(step, (seconds / step).rounded() * step)
    }

    static func text(forSeconds seconds: Double) -> String {
        if seconds < 60 { return "Less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "About \(minutes) min left" }
        if seconds >= 24 * 3600 {
            let days = Int((seconds / 86_400).rounded())
            return days == 1 ? "About 1 day left" : "About \(days) days left"
        }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "About \(hours) hr left" : "About \(hours) hr \(rest) min left"
    }
}
