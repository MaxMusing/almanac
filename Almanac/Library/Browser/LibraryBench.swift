import AppKit
import WebKit

/// `--library-bench <dir>` opens articles every way a person can: Library home, search, links
/// inside articles, back and forward, quick re-clicks, recents, chat citations into the reader,
/// and after the web content process dies. Each open must be shown within the timeout and
/// have text in the DOM and ink on screen. Writes `results.json` and a summary to `tour.log`;
/// exits non-zero if any open stalls or is blank (see Scripts/library-bench.sh).
@MainActor
enum LibraryBench {
    static var directory: URL? { UITour.path(after: "--library-bench") }

    struct Open: Codable {
        var step: String
        var via: String
        var surface: ArticleLoadMonitor.Surface
        var path: String?
        var milliseconds: Double?
        /// shown, missing, stalled (never shown), blank (shown with nothing on screen), or wrong
        /// (another article than the one asked for).
        var outcome: String
        var textLength: Int?
        /// Images that finished loading without decoding (broken), and one of their URLs.
        var brokenImages: Int?
        var brokenSample: String?
        /// Share of sampled pixels in the web view that differ from its background.
        var ink: Double?
    }

    struct Summary: Codable {
        var opens: Int
        var shown: Int
        var failures: [String]
        var p50: Double
        var p95: Double
        var max: Double
        var byVia: [String: [Double]]
    }

    static let timeout: Double = 8
    private static var opens: [Open] = []
    private static var page: WKWebView?

    static func run(app: AppState, dir: URL) async {
        app.prefs.prefs.onboardingComplete = true
        await pause(0.5)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.appearance = NSAppearance(named: UITour.appearances.first == "dark" ? .darkAqua : .aqua)
        if let window = UITour.mainWindow() {
            window.setContentSize(NSSize(width: 1280, height: 820))
            window.center()
        }
        let browser = app.browser
        page = browser.page.webView
        app.chat.readerVisible = false
        browser.resetForTour()
        app.chat.libraryOpen = true
        await pause(1.0)
        guard let archive = app.library.primaryArchiveID else {
            UITour.log("no Library archive installed")
            NSApp.terminate(nil)
            return
        }

        if let main = app.library.mainPage(archiveID: archive) {
            await measure("home-main", via: "home") {
                browser.openArticle(ArticleRef(archiveID: archive, path: main, title: "Main page"))
            }
        }
        // Articles linked from the collection's main page, for quick re-clicks and citations.
        let linked = await articleLinks(in: browser.page.webView)
        UITour.log("main page links: \(linked.count)")

        for query in ["Earth", "Albert Einstein", "World War II", "India", "Moon", "Taylor Swift"] {
            browser.search(query)
            let started = Date()
            while browser.results.selectedHit == nil, Date().timeIntervalSince(started) < 3 { await pause(0.05) }
            await measure("search-\(query)", via: "search") { browser.openSelectedResult() }
        }
        // Return straight after typing opens this query's top hit, not the last one's.
        await measure("search-return-at-once", via: "search", expect: "United_States") {
            browser.search("United States")
            browser.openSelectedResult()
        }
        for i in 0..<6 {
            await measure("link-\(i + 1)", via: "link") { await follow(in: browser, index: i * 3) }
        }
        for i in 0..<4 { await move("back-\(i + 1)", in: browser, by: -1) }
        for i in 0..<2 { await move("forward-\(i + 1)", in: browser, by: 1) }

        if linked.count >= 3 {
            await measure("rapid-three", via: "rapid") {
                for ref in linked.prefix(3) {
                    browser.openArticle(ref)
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }
        }
        await measure("rapid-link-back", via: "rapid") {
            await clickLink(in: browser.page.webView, index: 1)
            try? await Task.sleep(for: .milliseconds(40))
            browser.back()
        }
        browser.open(.home)
        await pause(0.5)
        for i in 1...2 where browser.visibleRecents.count > i {
            let ref = browser.visibleRecents[i].ref
            await measure("recent-\(i)", via: "recents") { browser.openArticle(ref) }
            browser.open(.home)
            await pause(0.3)
        }
        browser.search("Moon")
        await pause(0.8)
        await measure("search-same-again", via: "search") { browser.openSelectedResult() }
        await measure("page-crash", via: "crash") { crashWebContent(browser.page.webView) }
        // Away to a chat and back: the same web view is put back in the window.
        app.chat.libraryOpen = false
        await pause(0.8)
        await check("return-to-library", via: "return") { app.chat.libraryOpen = true }

        // Chat citations open the reader inspector beside the conversation.
        app.chat.libraryOpen = false
        await pause(0.6)
        for (i, ref) in linked.dropFirst(3).prefix(6).enumerated() {
            let citation = Citation(
                id: UUID().uuidString, index: i + 1, title: ref.title, path: ref.path, archiveID: ref.archiveID,
                snippet: sentence(in: app.library.readPlain(archiveID: ref.archiveID, path: ref.path, maxChars: 3000)))
            await measure("reader-\(i + 1)", via: "citation", surface: .reader) { app.chat.openCitation(citation) }
        }
        await measure("reader-crash", via: "crash", surface: .reader) {
            if let web = readerWebView(excluding: browser.page.webView) { crashWebContent(web) }
        }
        app.chat.closeReader()

        finish(dir: dir)
    }

    // MARK: Measuring

    private static func measure(
        _ step: String, via: String, surface: ArticleLoadMonitor.Surface = .page, expect: String? = nil,
        _ trigger: () async -> Void
    ) async {
        var record: ArticleLoadMonitor.Record?
        let token = ArticleLoadMonitor.shared.observe { r in
            if r.surface == surface, r.outcome != .superseded { record = r }
        }
        defer { ArticleLoadMonitor.shared.stopObserving(token) }
        let crashesBefore = ArticleLoadMonitor.shared.webContentCrashes
        await trigger()
        let started = Date()
        while record == nil, Date().timeIntervalSince(started) < timeout { await pause(0.02) }
        var open = Open(step: step, via: via, surface: surface, path: record.map { "\($0.archiveID)/\($0.path)" }, outcome: "stalled")
        if let record {
            open.milliseconds = record.milliseconds
            open.outcome = record.outcome.rawValue
            await pause(0.3)
            let web = surface == .page ? page : readerWebView(excluding: page)
            if let web {
                open.textLength = await textLength(web)
                (open.brokenImages, open.brokenSample) = await brokenImages(web)
                open.ink = ink(of: web)
                if record.outcome == .shown, (open.textLength ?? 0) < 200 || (open.ink ?? 0) < 0.002 {
                    open.outcome = "blank"
                }
            }
        }
        if let expect, open.outcome == "shown", !(record?.path.hasSuffix(expect) ?? false) { open.outcome = "wrong" }
        if via == "crash", ArticleLoadMonitor.shared.webContentCrashes == crashesBefore {
            open.outcome = "stalled"
        }
        opens.append(open)
        let ms = open.milliseconds.map { "\(Int($0)) ms" } ?? "-"
        UITour.log(
            "\(step): \(open.outcome) \(ms) text \(open.textLength ?? 0) ink \(String(format: "%.3f", open.ink ?? 0)) broken \(open.brokenImages ?? 0) \(open.path ?? "") \(open.brokenSample ?? "")"
        )
        if open.outcome != "shown", let dir = directory, let window = UITour.mainWindow() {
            WindowSnapshot.capture(window, to: dir.appendingPathComponent("fail-\(step).png"))
        }
        await pause(0.15)
    }

    /// For screens that come back without loading: shown means text in the DOM and ink on screen.
    private static func check(_ step: String, via: String, _ trigger: () async -> Void) async {
        await trigger()
        await pause(0.6)
        var open = Open(step: step, via: via, surface: .page, outcome: "blank")
        if let page {
            open.textLength = await textLength(page)
            open.ink = ink(of: page)
            if (open.textLength ?? 0) >= 200, (open.ink ?? 0) >= 0.002 { open.outcome = "shown" }
        }
        opens.append(open)
        UITour.log("\(step): \(open.outcome) text \(open.textLength ?? 0) ink \(String(format: "%.3f", open.ink ?? 0))")
        if open.outcome != "shown", let dir = directory, let window = UITour.mainWindow() {
            WindowSnapshot.capture(window, to: dir.appendingPathComponent("fail-\(step).png"))
        }
    }

    private static func finish(dir: URL) {
        let shown = opens.filter { $0.outcome == "shown" }
        let times = shown.compactMap(\.milliseconds).sorted()
        func pct(_ p: Double) -> Double { times.isEmpty ? 0 : times[min(times.count - 1, Int(Double(times.count) * p))] }
        var byVia: [String: [Double]] = [:]
        for o in shown { byVia[o.via, default: []].append((o.milliseconds ?? 0).rounded()) }
        let summary = Summary(
            opens: opens.count, shown: shown.count,
            failures: opens.filter { $0.outcome != "shown" }.map { "\($0.step): \($0.outcome)" },
            p50: pct(0.5).rounded(), p95: pct(0.95).rounded(), max: (times.last ?? 0).rounded(), byVia: byVia)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Output: Codable {
            var summary: Summary
            var opens: [Open]
        }
        if let data = try? encoder.encode(Output(summary: summary, opens: opens)) {
            try? data.write(to: dir.appendingPathComponent("results.json"))
        }
        UITour.log(
            "summary: \(summary.shown)/\(summary.opens) shown, p50 \(Int(summary.p50)) ms, p95 \(Int(summary.p95)) ms, max \(Int(summary.max)) ms"
        )
        if !summary.failures.isEmpty { UITour.log("failures: \(summary.failures.joined(separator: ", "))") }
        exit(summary.failures.isEmpty ? 0 : 1)
    }

    // MARK: Driving the page

    /// Back or forward. Landing on another article is a load; landing on the article already
    /// showing is a return; other screens aren't the article page's business.
    private static func move(_ step: String, in browser: LibraryBrowser, by offset: Int) async {
        let target = browser.position + offset
        guard browser.entries.indices.contains(target) else { return }
        let go = { offset < 0 ? browser.back() : browser.forward() }
        guard case .article(let ref) = browser.entries[target].route else {
            go()
            UITour.log("\(step): not an article")
            await pause(0.4)
            return
        }
        if ref.archiveID == browser.page.ref?.archiveID, ref.path == browser.page.ref?.path {
            await check(step, via: offset < 0 ? "back" : "forward") { go() }
        } else {
            await measure(step, via: offset < 0 ? "back" : "forward", expect: ref.path) { go() }
        }
    }

    /// Clicks a link to another article. WebKit ignores a click that only activates the window
    /// (Almanac in the background), so a click that doesn't navigate falls back to a script click.
    private static func follow(in browser: LibraryBrowser, index: Int) async {
        let position = browser.position
        await clickLink(in: browser.page.webView, index: index)
        let started = Date()
        while browser.position == position, Date().timeIntervalSince(started) < 1 { await pause(0.05) }
        guard browser.position == position else { return }
        UITour.log("click missed (link \(index)); clicking from script")
        _ = try? await browser.page.webView.evaluateJavaScript(linksJS + "links.length && links[\(index) % links.length].click();")
    }

    private static let linksJS = """
        var links = Array.prototype.filter.call(document.querySelectorAll('p a[href]'), function(a) {
          var h = a.getAttribute('href') || '';
          return h && h[0] !== '#' && !/^[a-z]+:/i.test(h) && a.offsetParent !== null && a.getClientRects().length;
        });
        """

    /// Clicks the `index`th visible link to another article with real mouse events.
    private static func clickLink(in web: WKWebView, index: Int) async {
        let js = """
            (function(){
            \(linksJS)
              if (!links.length) return null;
              var a = links[\(index) % links.length];
              a.scrollIntoView({ block: 'center', behavior: 'instant' });
              var r = a.getClientRects()[0];
              var x = r.left + Math.min(r.width / 2, 8), y = r.top + r.height / 2;
              var hit = document.elementFromPoint(x, y);
              return hit && a.contains(hit) ? [x, y] : null;
            })();
            """
        guard let point = try? await web.evaluateJavaScript(js) as? [Double], point.count == 2,
            let window = web.window
        else {
            UITour.log("no link to click")
            return
        }
        await pause(0.1)
        let inView = NSPoint(x: point[0], y: web.isFlipped ? point[1] : web.bounds.height - point[1])
        let location = web.convert(inView, to: nil)
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0)
            {
                NSApp.postEvent(event, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// Up to 12 distinct articles linked from the page's paragraphs and lists.
    private static func articleLinks(in web: WKWebView) async -> [ArticleRef] {
        let js = """
            JSON.stringify(Array.prototype.map.call(document.querySelectorAll('a[href]'), function(a) {
              return [a.href, a.textContent.trim()];
            }))
            """
        guard let json = try? await web.evaluateJavaScript(js) as? String,
            let pairs = try? JSONDecoder().decode([[String]].self, from: Data(json.utf8))
        else { return [] }
        var seen = Set<String>()
        var refs: [ArticleRef] = []
        for pair in pairs where pair.count == 2 && !pair[1].isEmpty {
            guard let url = URL(string: pair[0]), url.fragment == nil, let target = ArticleRenderer.article(from: url),
                !target.path.contains("."), seen.insert(target.path).inserted
            else { continue }
            refs.append(ArticleRef(archiveID: target.archiveID, path: target.path, title: pair[1]))
            if refs.count == 12 { break }
        }
        return refs
    }

    /// A sentence from the middle of an article, to highlight as a citation would.
    private static func sentence(in text: String?) -> String? {
        guard let text, text.count > 1200 else { return nil }
        let middle = text.dropFirst(text.count / 2)
        guard let start = middle.firstIndex(of: "."), let next = middle[start...].dropFirst(2).firstIndex(of: ".") else {
            return nil
        }
        let s = middle[middle.index(start, offsetBy: 2)..<next].trimmingCharacters(in: .whitespacesAndNewlines)
        return s.count > 30 ? s : nil
    }

    private static func crashWebContent(_ web: WKWebView) {
        guard let pid = (web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 else {
            UITour.log("no web content process")
            return
        }
        kill(pid, SIGKILL)
    }

    private static func readerWebView(excluding page: WKWebView?) -> WKWebView? {
        func find(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView, web !== page, web.window != nil, !web.isHiddenOrHasHiddenAncestor {
                return web
            }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return UITour.mainWindow()?.contentView.flatMap(find)
    }

    private static func textLength(_ web: WKWebView) async -> Int {
        let value = try? await web.evaluateJavaScript("document.body ? document.body.innerText.length : 0")
        return (value as? NSNumber)?.intValue ?? 0
    }

    private static func brokenImages(_ web: WKWebView) async -> (Int, String?) {
        let js = """
            (function(){
              var b = Array.prototype.filter.call(document.images, function(i) { return i.complete && i.naturalWidth === 0 && i.currentSrc; });
              return [b.length, b.length ? b[0].currentSrc : ''];
            })();
            """
        guard let value = try? await web.evaluateJavaScript(js) as? [Any], value.count == 2 else { return (0, nil) }
        let sample = value[1] as? String
        return ((value[0] as? NSNumber)?.intValue ?? 0, sample?.isEmpty == false ? sample : nil)
    }

    /// Share of pixels in the web view's area of the window that aren't its background colour.
    private static func ink(of web: WKWebView) -> Double {
        guard let window = web.window, let image = WindowSnapshot.image(of: window) else { return 0 }
        let scale = CGFloat(image.width) / window.frame.width
        let rect = web.convert(web.bounds, to: nil)
        let crop = CGRect(
            x: rect.minX * scale, y: (window.frame.height - rect.maxY) * scale, width: rect.width * scale,
            height: rect.height * scale
        ).integral
        guard let region = image.cropping(to: crop), let data = region.dataProvider?.data,
            let bytes = CFDataGetBytePtr(data)
        else { return 0 }
        let bpr = region.bytesPerRow
        let bpp = max(4, region.bitsPerPixel / 8)
        var counts = [Int](repeating: 0, count: 256)
        var samples: [UInt8] = []
        var y = 0
        while y < region.height {
            var x = 0
            while x < region.width {
                let i = y * bpr + x * bpp
                let lum = UInt8((Int(bytes[i]) + Int(bytes[i + 1]) + Int(bytes[i + 2])) / 3)
                counts[Int(lum)] += 1
                samples.append(lum)
                x += 3
            }
            y += 3
        }
        guard let background = counts.indices.max(by: { counts[$0] < counts[$1] }), !samples.isEmpty else { return 0 }
        let inked = samples.filter { abs(Int($0) - background) > 48 }.count
        return Double(inked) / Double(samples.count)
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}
