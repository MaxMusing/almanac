import Foundation

/// The download speed this Mac usually gets, learned from real downloads and kept in
/// preferences, so onboarding can say how long a Library takes ("about 3 hours"). Never a guess:
/// until Almanac has watched something download for `reliableAfter` seconds it has no estimate.
///
/// It's a slow exponentially weighted average of the live speed `DownloadETA` measures (itself
/// smoothed over a few seconds), so one slow evening or a burst doesn't swing it.
struct MeasuredSpeed: Codable, Equatable, Sendable {
    /// Smoothed bytes per second.
    var bytesPerSecond: Double = 0
    /// Seconds of downloading it has seen, up to `longestHistory`.
    var seconds: Double = 0

    /// Seconds of downloading the average mostly reflects.
    static let timeConstant: TimeInterval = 600
    /// Seconds of downloading before there's an estimate.
    static let reliableAfter: TimeInterval = 10
    /// The most one observation counts for, so a gap (sleep, a stall) can't outweigh the rest.
    static let longestStep: TimeInterval = 30
    /// Speeds outside this range are clamped: 1 KB/s to 20 Gbit/s.
    static let slowest: Double = 1_000
    static let fastest: Double = 2_500_000_000
    static let longestHistory: TimeInterval = 365 * 86_400
    /// Estimates stop here (a year).
    static let longestEstimate: TimeInterval = 365 * 86_400

    var isReliable: Bool { seconds >= Self.reliableAfter && bytesPerSecond.isFinite && bytesPerSecond > 0 }

    /// Folds in `speed` (bytes per second) seen for `duration` seconds. Ignores anything that
    /// isn't a real, positive speed or time.
    mutating func observe(_ speed: Double, for duration: TimeInterval) {
        guard speed.isFinite, speed > 0, duration.isFinite, duration > 0 else { return }
        let speed = min(max(speed, Self.slowest), Self.fastest)
        let step = min(duration, Self.longestStep)
        if bytesPerSecond.isFinite, bytesPerSecond > 0 {
            bytesPerSecond += (1 - exp(-step / Self.timeConstant)) * (speed - bytesPerSecond)
        } else {
            bytesPerSecond = speed
        }
        let seen = seconds.isFinite ? max(0, seconds) : 0
        seconds = min(Self.longestHistory, seen + step)
    }

    /// Seconds `bytes` take at this speed; nil before there's a measurement or with nothing to download.
    func seconds(toDownload bytes: Int64) -> TimeInterval? {
        guard isReliable, bytes > 0 else { return nil }
        let time = Double(bytes) / bytesPerSecond
        guard time.isFinite, time >= 0 else { return nil }
        return min(time, Self.longestEstimate)
    }

    /// Feeds the live speed into a `MeasuredSpeed` every few seconds while something downloads.
    struct Recorder: Sendable {
        static let interval: TimeInterval = 5
        private var last: Date?

        /// `live` is `DownloadETA.measuredBytesPerSecond`: nil while nothing downloads or the
        /// estimate is still warming up, which ends the stretch being timed. Returns whether
        /// `speed` changed.
        mutating func record(_ live: Double?, at now: Date, into speed: inout MeasuredSpeed) -> Bool {
            guard let live else {
                last = nil
                return false
            }
            guard let since = last else {
                last = now
                return false
            }
            let elapsed = now.timeIntervalSince(since)
            if elapsed < 0 { last = now }
            guard elapsed >= Self.interval else { return false }
            last = now
            let before = speed
            speed.observe(live, for: elapsed)
            return speed != before
        }
    }
}

/// How long a download takes, in calm, rounded words.
enum DownloadTime {
    /// "less than a minute", "about 7 minutes", "about 20 minutes", "about an hour",
    /// "about 3 hours", "about a day", "about 4 days", "more than a month"; nil for a time
    /// that isn't one (negative, NaN or infinite).
    static func phrase(seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        if seconds < 60 { return "less than a minute" }
        let minutes = Int((seconds / 60).rounded())
        if minutes <= 1 { return "about a minute" }
        if minutes < 10 { return "about \(minutes) minutes" }
        if minutes < 50 { return "about \(Int((Double(minutes) / 5).rounded()) * 5) minutes" }
        let hours = seconds / 3600
        if hours < 1.5 { return "about an hour" }
        if hours < 20 { return "about \(Int(hours.rounded())) hours" }
        if hours < 36 { return "about a day" }
        let days = Int((hours / 24).rounded())
        return days > 30 ? "more than a month" : "about \(days) days"
    }

    /// "about 3 hours" for `bytes` at the measured speed; nil before there's a measurement.
    static func estimate(bytes: Int64, at speed: MeasuredSpeed?) -> String? {
        speed?.seconds(toDownload: bytes).flatMap { phrase(seconds: $0) }
    }

    /// "About 3 hours at your usual speed", for onboarding's recommended Library.
    static func sentence(bytes: Int64, at speed: MeasuredSpeed?) -> String? {
        estimate(bytes: bytes, at: speed).map { "\($0.prefix(1).uppercased())\($0.dropFirst()) at your usual speed" }
    }
}
