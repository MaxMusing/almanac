import XCTest

@testable import Almanac

/// Settings › Updates: the status line, and what Sparkle's update cycles leave it saying.
@MainActor
final class UpdatesTests: XCTestCase {
    func testUpdateStatusText() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var status = UpdateStatus(isAvailable: false)
        XCTAssertEqual(status.text(now: now), UpdateStatus.unavailableText)

        status = UpdateStatus(isAvailable: true)
        XCTAssertEqual(status.text(now: now), "Not checked yet.")

        status.lastChecked = now.addingTimeInterval(-20)
        XCTAssertEqual(status.text(now: now), "Last checked just now.")

        status.isChecking = true
        XCTAssertEqual(status.text(now: now), "Checking…")

        status.finishCycle(.noUpdate, lastChecked: now)
        XCTAssertFalse(status.isChecking)
        XCTAssertEqual(status.text(now: now), "You're up to date. Last checked just now.")
        XCTAssertTrue(status.text(now: now.addingTimeInterval(3 * 3600)).hasPrefix("You're up to date. Last checked "))
        XCTAssertNotEqual(status.text(now: now.addingTimeInterval(3 * 3600)), status.text(now: now))

        status.result = .available(version: "0.2.0")
        XCTAssertEqual(status.text(now: now), "Almanac 0.2.0 is available.")

        status.isChecking = true
        status.finishCycle(.failed, lastChecked: now)
        XCTAssertEqual(status.result, .failed)
        XCTAssertEqual(status.text(now: now), "Couldn't check for updates. Try again later.")
    }

    func testAFoundUpdateOutlastsItsCycle() {
        var status = UpdateStatus(isAvailable: true, isChecking: true)
        status.result = .available(version: "0.2.0")
        status.finishCycle(.canceled, lastChecked: Date())
        XCTAssertEqual(status.result, .available(version: "0.2.0"), "\"Later\" in Sparkle's window")
        XCTAssertFalse(status.isChecking)
        XCTAssertNotNil(status.lastChecked)
    }

    func testSparkleErrorsMapToOutcomes() {
        let domain = "SUSparkleErrorDomain"
        XCTAssertEqual(UpdateStatus.CycleOutcome(error: nil), .finished)
        XCTAssertEqual(UpdateStatus.CycleOutcome(error: NSError(domain: domain, code: 1001)), .noUpdate)
        XCTAssertEqual(UpdateStatus.CycleOutcome(error: NSError(domain: domain, code: 4007)), .canceled)
        XCTAssertEqual(UpdateStatus.CycleOutcome(error: NSError(domain: domain, code: 2001)), .failed)
        XCTAssertEqual(UpdateStatus.CycleOutcome(error: NSError(domain: NSURLErrorDomain, code: 1001)), .failed)
    }

    func testUpdatesAreVerifiedBeforeExtraction() throws {
        // The test host is the app, so this is the app's own Info.plist.
        XCTAssertEqual(Bundle.main.bundleIdentifier, "io.github.maxmusing.almanac")
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        try XCTSkipIf(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "updates are off in this build")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool, true)
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "SURequireSignedFeed"))
    }

    func testDebugBuildsShowUpdatesAsUnavailable() {
        let updater = AppUpdater()
        XCTAssertFalse(updater.isAvailable, "tests run a Debug build")
        XCTAssertFalse(updater.canCheckForUpdates, "Check for Updates… is shown disabled")
        XCTAssertEqual(updater.status.text(), UpdateStatus.unavailableText)

        updater.simulate(UpdateStatus(isAvailable: true, result: .upToDate, lastChecked: Date()))
        XCTAssertTrue(updater.canCheckForUpdates)
        updater.simulate(nil)
        XCTAssertFalse(updater.canCheckForUpdates)
        XCTAssertEqual(updater.status, UpdateStatus(isAvailable: false))
    }
}
