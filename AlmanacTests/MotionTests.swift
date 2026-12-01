import XCTest

@testable import Almanac

/// Looping motion comes from the clock, so it can be checked frame by frame.
final class MotionTests: XCTestCase {
    private func date(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    func testRampGoesFromZeroToOneEachPeriod() {
        let period = DS.Motion.Loop.spin
        XCTAssertEqual(DS.Motion.Loop.ramp(date(0), period: period), 0, accuracy: 1e-9)
        XCTAssertEqual(DS.Motion.Loop.ramp(date(period / 4), period: period), 0.25, accuracy: 1e-9)
        XCTAssertEqual(DS.Motion.Loop.ramp(date(period * 3 / 4), period: period), 0.75, accuracy: 1e-9)
        XCTAssertEqual(DS.Motion.Loop.ramp(date(period * 10 + period / 2), period: period), 0.5, accuracy: 1e-6)
    }

    func testRampStaysInRangeBeforeTheReferenceDate() {
        for t in stride(from: -3.0, to: 3.0, by: 0.07) {
            let value = DS.Motion.Loop.ramp(date(t), period: DS.Motion.Loop.shimmer)
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThan(value, 1)
        }
    }

    func testPulseGoesOutAndBackEased() {
        let half = DS.Motion.Loop.pulseHalf
        XCTAssertEqual(DS.Motion.Loop.pulse(date(0), half: half), 0, accuracy: 1e-9)
        XCTAssertEqual(DS.Motion.Loop.pulse(date(half / 2), half: half), 0.5, accuracy: 1e-9)
        XCTAssertEqual(DS.Motion.Loop.pulse(date(half), half: half), 1, accuracy: 1e-9)
        XCTAssertEqual(DS.Motion.Loop.pulse(date(half * 1.5), half: half), 0.5, accuracy: 1e-9)
        // Eased: slow at the ends.
        XCTAssertLessThan(DS.Motion.Loop.pulse(date(half / 10), half: half), 0.1)
    }

    func testNoRepeatingAnimationTokensRemain() throws {
        // A repeating animation loops every layout change in its transaction; loops use `Loop` instead.
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Almanac")
        guard let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            throw XCTSkip("sources not found")
        }
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(text.contains(".repeatForever("), "\(url.lastPathComponent) uses repeatForever")
        }
    }
}
