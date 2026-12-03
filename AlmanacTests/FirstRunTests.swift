import SwiftUI
import XCTest

@testable import Almanac

/// Onboarding's Library step: a plain line on what each item is for, and honest download times
/// from the speed this Mac has measured (`MeasuredSpeed`), never a guess.
@MainActor
final class FirstRunTests: XCTestCase {
    private let catalog = CatalogStore.bundled()

    // MARK: Descriptions

    func testEveryLibraryCollectionSaysWhatItsForInOneLine() {
        let collections = catalog.library.filter { $0.source == "kiwix" }
        XCTAssertGreaterThan(collections.count, 30)
        for item in collections {
            let text = item.description ?? ""
            XCTAssertFalse(text.isEmpty, "\(item.id) needs a description")
            XCTAssertFalse(text.hasSuffix("."), item.id)
            XCTAssertFalse(text.contains("\n"), item.id)
            XCTAssertLessThanOrEqual(text.count, 80, item.id)
            let words = text.split(separator: " ").count
            XCTAssertTrue((4...14).contains(words), "\(item.id): \(words) words")
        }
        // Map packs say how detailed they are.
        for item in catalog.library where item.source == "pmtiles" {
            XCTAssertFalse(item.description?.isEmpty ?? true, item.id)
        }
    }

    func testRecommendedLibraryDescribesEverythingItHolds() {
        let model = CatalogStore.recommendedModel(forMemoryGB: 16, catalog: catalog)
        for freeGB: Int64 in [80, 120, 300, 1_000] {
            for language in ["en-US", "de-DE"] {
                let r = RecommendedLibrary.choose(
                    catalog: catalog, model: model, modelInstalled: false, freeBytes: freeGB * RecommendedLibrary.gigabyte,
                    preferredLanguages: [language], timeZone: "America/Toronto", region: "CA"
                ) { item, variant in RecommendedLibrary.bytes(of: item, variant: variant) }
                XCTAssertFalse(r.contents.isEmpty)
                XCTAssertEqual(r.contents.first?.title, model.name)
                XCTAssertEqual(Set(r.contents.map(\.title)).count, r.contents.count, "titles repeat")
                for line in r.contents {
                    XCTAssertFalse(line.detail?.isEmpty ?? true, "\(freeGB) GB \(language): \(line.title)")
                }
            }
        }
    }

    /// The real list, rendered offscreen at onboarding's width: every line is there, and the
    /// descriptions wrap instead of being cut off.
    func testContentsListWrapsRatherThanTruncates() {
        let short = [RecommendedLibrary.Line(title: "WikiMed", detail: "Medicine")]
        let long = [
            RecommendedLibrary.Line(
                title: "WikiMed",
                detail: "Medical reference for emergencies and everyday health, and a long line that has to wrap at this width")
        ]
        func height(_ lines: [RecommendedLibrary.Line], width: CGFloat) -> CGFloat {
            let view = NSHostingView(rootView: LibraryContentsList(lines: lines).frame(width: width))
            view.frame = NSRect(x: 0, y: 0, width: width, height: 10)
            view.layoutSubtreeIfNeeded()
            return view.fittingSize.height
        }
        XCTAssertGreaterThan(height(long, width: 200), height(short, width: 200) + 10, "the long description should wrap")
        XCTAssertGreaterThan(height(long, width: 200), height(long, width: 900), "narrower means taller, never cut")

        let model = CatalogStore.recommendedModel(forMemoryGB: 16, catalog: catalog)
        let r = RecommendedLibrary.choose(
            catalog: catalog, model: model, modelInstalled: false, freeBytes: 1_000 * RecommendedLibrary.gigabyte,
            preferredLanguages: ["en-US"], timeZone: "America/Toronto", region: "CA"
        ) { item, variant in RecommendedLibrary.bytes(of: item, variant: variant) }
        let oneLine = height(Array(r.contents.prefix(1)), width: 440)
        XCTAssertGreaterThanOrEqual(height(r.contents, width: 440), oneLine * CGFloat(r.contents.count), "every line shows")
    }

    // MARK: Measured speed

    func testNoEstimateBeforeAnythingHasDownloaded() {
        XCTAssertNil(DownloadTime.estimate(bytes: 38_000_000_000, at: nil))
        XCTAssertNil(DownloadTime.estimate(bytes: 38_000_000_000, at: MeasuredSpeed()))
        var speed = MeasuredSpeed()
        speed.observe(10_000_000, for: 5)
        XCTAssertFalse(speed.isReliable, "five seconds isn't enough to go on")
        XCTAssertNil(DownloadTime.sentence(bytes: 38_000_000_000, at: speed))
        speed.observe(10_000_000, for: 5)
        XCTAssertTrue(speed.isReliable)
        // 38 GB at 10 MB/s: 3,800 s.
        XCTAssertEqual(DownloadTime.estimate(bytes: 38_000_000_000, at: speed), "about an hour")
        XCTAssertEqual(DownloadTime.sentence(bytes: 38_000_000_000, at: speed), "About an hour at your usual speed")
        XCTAssertNil(DownloadTime.estimate(bytes: 0, at: speed), "nothing to download, no estimate")
        XCTAssertNil(DownloadTime.estimate(bytes: -5, at: speed))
    }

    func testSpeedIgnoresNonsenseAndClamps() {
        var speed = MeasuredSpeed()
        for bad in [Double.nan, .infinity, -.infinity, 0, -10] {
            speed.observe(bad, for: 5)
            speed.observe(1_000_000, for: bad)
        }
        XCTAssertEqual(speed, MeasuredSpeed())
        speed.observe(1e15, for: 20)
        XCTAssertEqual(speed.bytesPerSecond, MeasuredSpeed.fastest)
        var slow = MeasuredSpeed()
        slow.observe(1, for: 20)
        XCTAssertEqual(slow.bytesPerSecond, MeasuredSpeed.slowest)
        let year = slow.seconds(toDownload: Int64.max) ?? 0
        XCTAssertTrue(year.isFinite)
        XCTAssertLessThanOrEqual(year, MeasuredSpeed.longestEstimate)
        // Broken values read from disk give no estimate rather than a wrong one.
        XCTAssertNil(MeasuredSpeed(bytesPerSecond: .nan, seconds: 100).seconds(toDownload: 1_000))
        XCTAssertNil(MeasuredSpeed(bytesPerSecond: -1, seconds: 100).seconds(toDownload: 1_000))
        var broken = MeasuredSpeed(bytesPerSecond: .infinity, seconds: .nan)
        broken.observe(2_000_000, for: 10)
        XCTAssertEqual(broken.bytesPerSecond, 2_000_000)
        XCTAssertEqual(broken.seconds, 10)
    }

    func testSpeedMovesSlowlyTowardsWhatItSees() {
        var speed = MeasuredSpeed()
        speed.observe(10_000_000, for: 30)
        // A minute at half the speed nudges it, it doesn't replace it.
        speed.observe(5_000_000, for: 30)
        speed.observe(5_000_000, for: 30)
        XCTAssertGreaterThan(speed.bytesPerSecond, 9_000_000)
        XCTAssertLessThan(speed.bytesPerSecond, 10_000_000)
        // A long gap counts as no more than `longestStep`.
        let before = speed
        speed.observe(1_000_000, for: 86_400)
        XCTAssertGreaterThan(speed.bytesPerSecond, 0.9 * before.bytesPerSecond)
        XCTAssertEqual(speed.seconds, before.seconds + MeasuredSpeed.longestStep)
        // An hour of the new speed and it has moved there.
        for _ in 0..<120 { speed.observe(1_000_000, for: 30) }
        XCTAssertEqual(speed.bytesPerSecond, 1_000_000, accuracy: 100_000)
    }

    func testSpeedSurvivesARoundTripThroughPreferences() throws {
        var prefs = AppPreferences()
        prefs.downloadSpeed = MeasuredSpeed(bytesPerSecond: 12_500_000, seconds: 600)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(decoded.downloadSpeed, prefs.downloadSpeed)
        // Nothing measured yet: the key is left out and reads back as nil.
        let fresh = try JSONEncoder().encode(AppPreferences())
        let freshKeys = try XCTUnwrap(JSONSerialization.jsonObject(with: fresh) as? [String: Any])
        XCTAssertNil(freshKeys["downloadSpeed"])
        XCTAssertNil(try JSONDecoder().decode(AppPreferences.self, from: fresh).downloadSpeed)
    }

    /// A preferences.json written before `downloadSpeed` existed: today's keys without it.
    func testPreferencesFromBeforeTheSpeedStillLoad() throws {
        var prefs = AppPreferences()
        prefs.onboardingComplete = true
        prefs.activeModelID = "qwen3.5-9b"
        prefs.wikipediaChoice = "mini"
        prefs.libraryLanguage = "de"
        prefs.downloadSpeed = MeasuredSpeed(bytesPerSecond: 12_500_000, seconds: 600)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs)) as? [String: Any])
        let removed = json.removeValue(forKey: "downloadSpeed")
        XCTAssertNotNil(removed, "a measured speed is written out")
        let old = try JSONDecoder().decode(AppPreferences.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.downloadSpeed)
        XCTAssertTrue(old.onboardingComplete)
        XCTAssertEqual(old.activeModelID, "qwen3.5-9b")
        XCTAssertEqual(old.wikipediaChoice, "mini")
        XCTAssertEqual(old.libraryLanguage, "de")

        // As Almanac 0.3.0 wrote it.
        let v030 = Data(
            #"{"onboardingComplete":true,"wikipediaChoice":"text","autoUpdateLibrary":true,"useTestWikipedia":false,"libraryLanguage":"en"}"#
                .utf8)
        let released = try JSONDecoder().decode(AppPreferences.self, from: v030)
        XCTAssertNil(released.downloadSpeed)
        XCTAssertNil(DownloadTime.estimate(bytes: 1_000_000_000, at: released.downloadSpeed), "no speed, no estimate")
    }

    func testRecorderFeedsTheLiveSpeedEveryFewSeconds() {
        var recorder = MeasuredSpeed.Recorder()
        var speed = MeasuredSpeed()
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(recorder.record(8_000_000, at: start, into: &speed), "the first tick only starts the clock")
        XCTAssertFalse(recorder.record(8_000_000, at: start.addingTimeInterval(2), into: &speed))
        XCTAssertTrue(recorder.record(8_000_000, at: start.addingTimeInterval(6), into: &speed))
        XCTAssertEqual(speed.bytesPerSecond, 8_000_000)
        XCTAssertEqual(speed.seconds, 6)
        // Nothing downloading (or warming up again) ends the stretch: the pause isn't counted.
        XCTAssertFalse(recorder.record(nil, at: start.addingTimeInterval(7), into: &speed))
        XCTAssertFalse(recorder.record(8_000_000, at: start.addingTimeInterval(500), into: &speed))
        XCTAssertTrue(recorder.record(8_000_000, at: start.addingTimeInterval(506), into: &speed))
        XCTAssertEqual(speed.seconds, 12)
        // A clock that jumps back restarts the stretch instead of stalling it.
        XCTAssertFalse(recorder.record(8_000_000, at: start, into: &speed))
        XCTAssertTrue(recorder.record(8_000_000, at: start.addingTimeInterval(5), into: &speed))
    }

    func testLiveEstimateOffersItsSpeedOnlyOnceWarm() {
        var eta = DownloadETA()
        let start = Date()
        var bytes: Int64 = 0
        for t in 0...10 {
            bytes += t > 0 ? 10_000_000 : 0
            eta.sample(downloaded: bytes, total: 10_000_000_000, at: start.addingTimeInterval(Double(t)))
            if t < Int(DownloadETA.warmUp) { XCTAssertNil(eta.measuredBytesPerSecond, "t=\(t)") }
        }
        XCTAssertEqual(eta.measuredBytesPerSecond ?? 0, 10_000_000, accuracy: 1)
        eta.restartSampling()
        XCTAssertNil(eta.measuredBytesPerSecond)
    }

    func testActivityLearnsTheSpeedOfRealDownloadsAndSavesIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = DownloadManager(recordsURL: dir.appendingPathComponent("active.json"), stagingDirectory: dir)
        var saved: [MeasuredSpeed] = []
        let activity = DownloadActivity(downloads: manager, catalog: catalog, existing: { _ in false }, speed: nil) {
            saved.append($0)
        }

        let start = Date(timeIntervalSince1970: 2_000_000)
        var group = DownloadGroup(id: "wikimed", label: "WikiMed", totalBytes: 1_000_000_000)
        for t in 0...90 {
            group.inFlightBytes = Int64(t) * 4_000_000
            activity.update([group], at: start.addingTimeInterval(Double(t)))
        }
        XCTAssertTrue(activity.speed.isReliable)
        XCTAssertEqual(activity.speed.bytesPerSecond, 4_000_000, accuracy: 1)
        // Warm after 3 s, first measured 5 s later and saved at once (t = 8), then once a minute.
        XCTAssertEqual(saved.count, 2, "saved at most once a minute while it runs")
        // Paused: no more measuring, and what's learned is kept.
        group.state = .paused
        activity.update([group], at: start.addingTimeInterval(91))
        XCTAssertEqual(saved.count, 3)
        XCTAssertEqual(saved.last, activity.speed)
        activity.update([group], at: start.addingTimeInterval(200))
        XCTAssertEqual(saved.count, 3, "nothing new to save")
    }

    // MARK: Words

    func testTimesReadAsCalmRoundedWords() {
        let cases: [(Double, String)] = [
            (0, "less than a minute"), (59, "less than a minute"), (80, "about a minute"), (7 * 60 + 10, "about 7 minutes"),
            (18 * 60, "about 20 minutes"), (23 * 60, "about 25 minutes"), (52 * 60, "about an hour"),
            (80 * 60, "about an hour"), (100 * 60, "about 2 hours"), (3.2 * 3600, "about 3 hours"),
            (19 * 3600, "about 19 hours"), (22 * 3600, "about a day"), (35 * 3600, "about a day"),
            (50 * 3600, "about 2 days"), (10 * 86_400, "about 10 days"), (45 * 86_400, "more than a month"),
        ]
        for (seconds, words) in cases {
            XCTAssertEqual(DownloadTime.phrase(seconds: seconds), words, "\(seconds) s")
        }
        for bad in [-1, Double.nan, .infinity, -.infinity] {
            XCTAssertNil(DownloadTime.phrase(seconds: bad))
        }
    }
}
