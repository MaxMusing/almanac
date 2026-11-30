import Foundation
import os

/// Times every article open, from the request to the moment the page is shown, in both the
/// full-page Library and the reader inspector. Each open is logged (subsystem
/// io.github.maxmusing.almanac, category "reader"), and the Library benchmark observes them.
@MainActor
final class ArticleLoadMonitor {
    enum Surface: String, Codable, Sendable { case page, reader }

    enum Outcome: String, Codable, Sendable {
        /// Styled and on screen.
        case shown
        /// The article isn't in the Library; the failure message is on screen.
        case missing
        /// Another open replaced it before it was shown.
        case superseded
    }

    struct Record: Codable, Sendable {
        var surface: Surface
        var archiveID: String
        var path: String
        var milliseconds: Double
        var outcome: Outcome
    }

    static let shared = ArticleLoadMonitor()

    private struct Pending {
        var archiveID: String
        var path: String
        var started: ContinuousClock.Instant
    }

    private var pending: [Surface: Pending] = [:]
    private(set) var records: [Record] = []
    private(set) var webContentCrashes = 0
    private var observers: [UUID: (Record) -> Void] = [:]
    private let log = Logger(subsystem: "io.github.maxmusing.almanac", category: "reader")

    func began(_ surface: Surface, archiveID: String, path: String) {
        if let open = pending[surface] { finish(surface, open, outcome: .superseded) }
        pending[surface] = Pending(archiveID: archiveID, path: path, started: .now)
    }

    func ended(_ surface: Surface, archiveID: String, path: String, outcome: Outcome) {
        guard let open = pending[surface], open.archiveID == archiveID, open.path == path else { return }
        finish(surface, open, outcome: outcome)
    }

    func webContentTerminated(_ surface: Surface) {
        webContentCrashes += 1
        log.error("\(surface.rawValue, privacy: .public): web content process ended; reloading")
    }

    @discardableResult
    func observe(_ handler: @escaping (Record) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func stopObserving(_ id: UUID) { observers[id] = nil }

    private func finish(_ surface: Surface, _ open: Pending, outcome: Outcome) {
        pending[surface] = nil
        let elapsed = ContinuousClock.now - open.started
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        let record = Record(surface: surface, archiveID: open.archiveID, path: open.path, milliseconds: ms, outcome: outcome)
        records.append(record)
        if records.count > 200 { records.removeFirst(records.count - 200) }
        log.info(
            "\(surface.rawValue, privacy: .public) \(outcome.rawValue, privacy: .public) in \(Int(ms)) ms: \(open.path, privacy: .public)"
        )
        for handler in observers.values { handler(record) }
    }
}
