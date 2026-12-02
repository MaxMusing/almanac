import AppKit
import WebKit

/// How Library articles are rendered, shared by the reader inspector and the full-page Library.
enum ArticleRenderer {
    enum Mode { case inspector, page }

    /// One store, kept in memory only, for every article web view (and the reader's prewarm), so a
    /// Library page's scripts can't keep cookies, local storage or databases between launches.
    @MainActor static let dataStore = WKWebsiteDataStore.nonPersistent()

    /// A web view that serves `zim://` content and applies Almanac's article styles before first paint.
    /// Load articles in it through `OfflineContentRules.whenReady`.
    @MainActor
    static func makeWebView(mode: Mode, messageHandler: WKScriptMessageHandler? = nil) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.setURLSchemeHandler(ZimSchemeHandler(), forURLScheme: ZimSchemeHandler.scheme)
        let controller = config.userContentController
        OfflineContentRules.install(in: controller)
        controller.addUserScript(
            WKUserScript(source: styleScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if mode == .page {
            controller.addUserScript(
                WKUserScript(source: pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if let messageHandler {
            controller.add(messageHandler, name: "almanac")
        }
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        // Tours capture the window even when something covers it; keep the page loading.
        if UITour.isActive { wv.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        return wv
    }

    /// `zim://content/<archive>/<path>` → archive and path, percent-decoded once. ZIM paths can
    /// contain a literal `%` (image names like `Moon%2C_1969.jpg`), so decoding twice breaks them.
    nonisolated static func article(from url: URL) -> (archiveID: String, path: String)? {
        guard url.scheme == ZimSchemeHandler.scheme else { return nil }
        let parts = url.path(percentEncoded: false).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// Whether `url` shows the article at `archiveID`/`path`, ignoring any #fragment.
    nonisolated static func url(_ url: URL?, shows archiveID: String, _ path: String) -> Bool {
        guard let url, let shown = article(from: url) else { return false }
        return shown.archiveID == archiveID && shown.path == path
    }

    static func jsString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        let arr = String(data: data, encoding: .utf8) ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    static let styleScript = """
        (function(){
          var css = `
          :root { color-scheme: light dark; --background-color-base: transparent !important; }
          .mw-page-container, .mw-page-container-inner, .mw-content-container, .vector-body {
                 background: transparent !important; max-width: none !important; min-width: 0 !important;
                 margin: 0 !important; padding: 0 !important; }
          .vector-header-container, .vector-column-start, .vector-column-end, .vector-page-toolbar,
          .vector-sticky-header, #mw-head, #mw-panel, #footer, .mw-footer, .zim-footer, #contentSub, .mw-indicators,
          .sidebar, .sidebar-list, table.sidebar { display: none !important; }
          .vector-page-titlebar, .mw-body-header, .mw-heading1 { border: none !important; box-shadow: none !important; }
          html, body, #content, #bodyContent, #mw-content-text, .mw-body, .mw-parser-output, main, article, .content {
                 background: transparent !important; }
          #content, .mw-body, main, article { max-width: none !important; margin: 0 !important; border: none !important;
                 padding-left: 0 !important; padding-right: 0 !important; box-shadow: none !important; }
          a.external, a[rel~="nofollow"] { background-image: none !important; padding-right: 0 !important; }
          a.external::after { content: none !important; }
          .sistersitebox, .side-box, .portalbox, .catlinks, #catlinks, .hatnote, .shortdescription, .reflist .mw-cite-backlink { display: none !important; }
          body { font: 15px/1.6 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif !important;
                 color: #0d0d0d !important; margin: 0 !important; padding: 20px 26px 110px !important;
                 max-width: none !important; -webkit-font-smoothing: antialiased; }
          p, li, dd, td, th, span, div { font-family: inherit !important; }
          h1, h2, h3, h4 { font-family: -apple-system, BlinkMacSystemFont, sans-serif !important; font-weight: 600 !important;
                 letter-spacing: -0.01em; line-height: 1.25 !important; border: none !important; color: inherit !important; }
          h1 { font-size: 24px !important; margin: 4px 0 12px !important; }
          h2 { font-size: 19px !important; margin: 30px 0 8px !important; }
          h3 { font-size: 16px !important; margin: 22px 0 6px !important; }
          a { color: #1d5fbf !important; text-decoration: none !important; }
          a:hover { text-decoration: underline !important; }
          img { max-width: 100% !important; height: auto !important; border-radius: 6px; }
          table { border-collapse: collapse !important; font-size: 13px !important; }
          th, td { border-color: rgba(0,0,0,.08) !important; padding: 6px 8px !important; }
          .infobox, table.infobox, .sidebar { float: none !important; width: 100% !important; max-width: 100% !important;
                 margin: 14px 0 18px !important; background: rgba(0,0,0,.025) !important;
                 border: 1px solid rgba(0,0,0,.08) !important; border-radius: 12px; overflow: hidden; }
          .mw-editsection, .noprint, .navbox, .metadata, .mbox-small, .ambox { display: none !important; }
          blockquote { border-left: 3px solid rgba(0,0,0,.15); margin-left: 0; padding-left: 14px; color: #5d5d5d; }
          mark.almanac-cite { background: rgba(255, 214, 10, .40); color: inherit; border-radius: 3px; padding: 1px 1px;
                 box-shadow: 0 0 0 2px rgba(255, 214, 10, .40); }
          footer.almanac-attribution { display: block !important; clear: both; margin: 44px 0 0 !important;
                 padding: 14px 0 96px !important; border-top: 1px solid rgba(0,0,0,.08); font-size: 12px !important; line-height: 1.5 !important;
                 color: #8f8f8f !important; letter-spacing: 0; }
          footer.almanac-attribution a { color: inherit !important; text-decoration: underline !important;
                 text-decoration-color: rgba(0,0,0,.18) !important; text-underline-offset: 2px; }
          @media (prefers-color-scheme: dark) {
            :root { --background-color-base: transparent !important; --color-base: #ececec !important;
                    --background-color-neutral-subtle: rgba(255,255,255,.04) !important;
                    --background-color-interactive-subtle: rgba(255,255,255,.05) !important;
                    --border-color-base: rgba(255,255,255,.12) !important; --border-color-subtle: rgba(255,255,255,.08) !important; }
            body, p, li, dd, dt, td, th, div, span, h1, h2, h3, h4, h5, h6, caption { color: #ececec !important; }
            a { color: #8ab4f8 !important; }
            th, td { border-color: rgba(255,255,255,.12) !important; }
            .infobox, table.infobox, .sidebar { background: rgba(255,255,255,.04) !important; border-color: rgba(255,255,255,.10) !important; color: inherit !important; }
            table, tr, th, td { background-color: transparent !important; color: inherit !important; }
            blockquote { color: #b4b4b4; border-color: rgba(255,255,255,.2); }
            mark.almanac-cite { background: rgba(255, 214, 10, .30); box-shadow: 0 0 0 2px rgba(255, 214, 10, .30); }
            footer.almanac-attribution { color: #8a8a8a !important; border-top-color: rgba(255,255,255,.10); }
            footer.almanac-attribution a { text-decoration-color: rgba(255,255,255,.22) !important; }
          }`;
          var s = document.createElement('style'); s.textContent = css;
          (document.head || document.documentElement).appendChild(s);
          // Move to the end of <head> once parsed so these rules still come after the page's own.
          document.addEventListener('DOMContentLoaded', function() { if (document.head) document.head.appendChild(s); });
          // "ready" once the text and the page's stylesheets are in, without waiting for images, so
          // the reader can show the article while pictures are still arriving.
          document.addEventListener('DOMContentLoaded', function() {
            var sent = false;
            var send = function() {
              if (sent) return; sent = true;
              requestAnimationFrame(function() {
                if (window.webkit && webkit.messageHandlers.almanac)
                  webkit.messageHandlers.almanac.postMessage({ type: 'ready', href: location.href });
              });
            };
            var pending = Array.prototype.filter.call(document.querySelectorAll('link[rel~="stylesheet"]'), function(l) {
              return !l.sheet;
            });
            if (!pending.length) return send();
            var left = pending.length;
            pending.forEach(function(l) {
              var done = function() { if (--left <= 0) send(); };
              l.addEventListener('load', done); l.addEventListener('error', done);
            });
            setTimeout(send, 800);
          });
          // The credit line at the end of the article: source · license · edition.
          window.almanacAttribution = function(a) {
            if (!a || !document.body || document.querySelector('footer.almanac-attribution')) return;
            var f = document.createElement('footer'); f.className = 'almanac-attribution';
            var add = function(node) {
              if (f.childNodes.length) f.appendChild(document.createTextNode(' · '));
              f.appendChild(node);
            };
            add(document.createTextNode(a.source));
            if (a.license) {
              var l = document.createTextNode(a.license);
              if (a.licenseURL) { l = document.createElement('a'); l.href = a.licenseURL; l.textContent = a.license; }
              add(l);
            }
            if (a.edition) add(document.createTextNode(a.edition));
            document.body.appendChild(f);
          };
          window.almanacHighlight = function(q, title) {
            var h1 = document.querySelector('h1');
            if (h1 && title && h1.textContent.trim().toLowerCase() === title.trim().toLowerCase()) { h1.style.display = 'none'; }
            if (!q) return false;
            var words = function(n) { if (q.length <= n) return q; var c = q.slice(0, n); var i = c.lastIndexOf(' '); return i > 12 ? c.slice(0, i) : c; };
            var tries = [words(300), words(120), words(60), words(30)];
            for (var i = 0; i < tries.length; i++) {
              var t = tries[i].trim(); if (t.length < 12) continue;
              var sel = window.getSelection(); sel.removeAllRanges();
              if (window.find(t, false, false, true, false, false, false)) {
                var r = sel.getRangeAt(0); var node = r.startContainer.parentElement;
                var mark = document.createElement('mark'); mark.className = 'almanac-cite';
                try { r.surroundContents(mark); node = mark; } catch (e) {}
                sel.removeAllRanges();
                node.scrollIntoView({block: 'center', behavior: 'instant'});
                return true;
              }
            }
            return false;
          };
        })();
        """

    /// The full-page reader: a centered reading measure, larger type, figures that float beside
    /// the text on wide windows, plus outline, scroll-spy and find-in-page helpers.
    static let pageScript = """
        (function(){
          var css = `
          body { font-size: 17px !important; line-height: 1.65 !important; max-width: 700px !important;
                 margin: 0 auto !important; padding: 36px 40px 160px !important; }
          h1 { font-size: 34px !important; line-height: 1.15 !important; letter-spacing: -0.022em !important;
               margin: 8px 0 6px !important; font-weight: 650 !important; }
          h2 { font-size: 23px !important; letter-spacing: -0.015em !important; margin: 44px 0 10px !important;
               scroll-margin-top: 24px; }
          h3 { font-size: 18px !important; margin: 30px 0 8px !important; scroll-margin-top: 24px; }
          p { margin: 0 0 16px !important; }
          .almanac-meta { font-size: 13px; color: #8f8f8f !important; margin: 0 0 26px; letter-spacing: 0; }
          figure[typeof~="mw:File/Thumb"], figure[typeof~="mw:File/Frame"], .thumb {
               float: none !important; display: table; max-width: 100% !important; margin: 24px auto !important; }
          figcaption, .thumbcaption { font-size: 13px !important; line-height: 1.45 !important; color: #5d5d5d !important;
               margin-top: 6px !important; text-align: left; display: table-caption; caption-side: bottom; }
          .infobox, table.infobox { font-size: 13px !important; line-height: 1.45 !important; }
          table:not(.infobox) { display: block; overflow-x: auto; max-width: 100%; }
          ul, ol { padding-left: 22px !important; }
          li { margin: 0 0 6px !important; }
          footer.almanac-attribution { padding-bottom: 120px !important; }
          mark.almanac-find { background: rgba(255, 214, 10, .45); color: inherit; border-radius: 3px;
               box-shadow: 0 0 0 1px rgba(255, 214, 10, .45); }
          mark.almanac-find.current { background: rgba(255, 159, 10, .85); box-shadow: 0 0 0 2px rgba(255, 159, 10, .85); }
          @media (min-width: 1000px) {
            figure[typeof~="mw:File/Thumb"]:not(.mw-halign-left):not(.mw-halign-center):not(.mw-halign-none), .tright {
                 float: right !important; clear: right; max-width: 280px !important; margin: 6px -48px 18px 28px !important; }
            figure.mw-halign-left, .tleft { float: left !important; clear: left; max-width: 280px !important;
                 margin: 6px 28px 18px -48px !important; }
          }
          @media (prefers-color-scheme: dark) {
            .almanac-meta { color: #8a8a8a !important; }
            figcaption, .thumbcaption { color: #b4b4b4 !important; }
            mark.almanac-find { background: rgba(255, 214, 10, .35); box-shadow: 0 0 0 1px rgba(255, 214, 10, .35); }
            mark.almanac-find.current { background: rgba(255, 159, 10, .75); color: #0d0d0d !important; }
          }`;
          var s = document.createElement('style'); s.textContent = css;
          (document.head || document.documentElement).appendChild(s);
          document.addEventListener('DOMContentLoaded', function() { if (document.head) document.head.appendChild(s); });

          var post = function(m) {
            if (window.webkit && webkit.messageHandlers.almanac) webkit.messageHandlers.almanac.postMessage(m);
          };
          var headings = function() {
            var root = document.getElementById('mw-content-text') || document.body;
            return Array.prototype.filter.call(root.querySelectorAll('h2, h3'), function(h) {
              return h.id && h.offsetParent !== null && h.textContent.trim().length > 0;
            });
          };

          window.almanacPage = {
            decorate: function(meta) {
              var h1 = document.querySelector('h1');
              if (h1 && meta && !document.querySelector('.almanac-meta')) {
                var d = document.createElement('div'); d.className = 'almanac-meta'; d.textContent = meta;
                h1.insertAdjacentElement('afterend', d);
              }
            },
            outline: function() {
              return headings().map(function(h) { return { id: h.id, text: h.textContent.trim(), level: +h.tagName[1] }; });
            },
            scrollTo: function(id) {
              var el = document.getElementById(id);
              if (el) window.scrollTo({ top: el.getBoundingClientRect().top + window.scrollY - 20, behavior: 'instant' });
            }
          };

          var ticking = false, last = null, lastY = -1, yTimer = null;
          window.addEventListener('scroll', function() {
            if (!yTimer) yTimer = setTimeout(function() {
              yTimer = null;
              if (window.scrollY !== lastY) { lastY = window.scrollY; post({ type: 'scroll', y: lastY }); }
            }, 150);
            if (ticking) return; ticking = true;
            requestAnimationFrame(function() {
              ticking = false;
              var hs = headings(), current = null;
              for (var i = 0; i < hs.length; i++) { if (hs[i].getBoundingClientRect().top <= 80) current = hs[i].id; else break; }
              if (current !== last) { last = current; post({ type: 'section', id: current || '' }); }
            });
          }, { passive: true });

          var find = { q: '', marks: [], index: -1 };
          var clearFind = function() {
            find.marks.forEach(function(m) {
              var p = m.parentNode; if (!p) return;
              p.replaceChild(document.createTextNode(m.textContent), m); p.normalize();
            });
            find.marks = []; find.index = -1;
          };
          var highlightAll = function(q) {
            var needle = q.toLowerCase();
            var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
              acceptNode: function(n) {
                var p = n.parentElement;
                if (!p || /^(SCRIPT|STYLE|NOSCRIPT|MARK)$/.test(p.tagName)) return NodeFilter.FILTER_REJECT;
                if (n.nodeValue.toLowerCase().indexOf(needle) < 0) return NodeFilter.FILTER_REJECT;
                return p.offsetParent === null && p !== document.body ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
              }
            });
            var nodes = []; while (walker.nextNode()) nodes.push(walker.currentNode);
            nodes.forEach(function(node) {
              var text = node.nodeValue, lower = text.toLowerCase(), at = 0, i, frag = document.createDocumentFragment();
              while ((i = lower.indexOf(needle, at)) >= 0) {
                if (i > at) frag.appendChild(document.createTextNode(text.slice(at, i)));
                var m = document.createElement('mark'); m.className = 'almanac-find';
                m.textContent = text.slice(i, i + needle.length); frag.appendChild(m); find.marks.push(m);
                at = i + needle.length;
              }
              if (at < text.length) frag.appendChild(document.createTextNode(text.slice(at)));
              node.parentNode.replaceChild(frag, node);
            });
          };
          window.almanacFind = function(q, step) {
            if (q !== find.q || step === 0) {
              clearFind(); find.q = q;
              if (!q) return { count: 0, index: 0 };
              highlightAll(q);
              find.index = -1;
              for (var i = 0; i < find.marks.length; i++) {
                if (find.marks[i].getBoundingClientRect().top >= 0) { find.index = i - 1; break; }
              }
              step = 1;
            }
            var n = find.marks.length;
            if (n === 0) return { count: 0, index: 0 };
            if (find.index >= 0 && find.marks[find.index]) find.marks[find.index].classList.remove('current');
            find.index = ((find.index + step) % n + n) % n;
            var cur = find.marks[find.index]; cur.classList.add('current');
            cur.scrollIntoView({ block: 'center', behavior: 'instant' });
            return { count: n, index: find.index + 1 };
          };
          window.almanacFindClear = function() { clearFind(); find.q = ''; };
        })();
        """
}

/// Serves Library content to web views at `zim://content/<archiveID>/<path>`.
///
/// Reads run on a background queue, so a long article or a page of photos never blocks the main
/// thread. WebKit raises an exception if a task it has stopped (the page moved on) is answered,
/// so stopped tasks are remembered and dropped.
final class ZimSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    nonisolated static let scheme = "zim"
    private static let queue = DispatchQueue(
        label: "io.github.maxmusing.almanac.zim-scheme", qos: .userInitiated, attributes: .concurrent)

    /// Tasks WebKit stopped before they were answered. Main thread only.
    private var stopped = Set<ObjectIdentifier>()

    nonisolated static func url(archiveID: String, path: String) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "content"
        c.path = "/" + archiveID + "/" + path
        return c.url
    }

    private struct SchemeTask: @unchecked Sendable {
        let task: any WKURLSchemeTask
    }

    private struct Resource: Sendable {
        var data: Data
        var mime: String
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, let (archiveID, path) = ArticleRenderer.article(from: url) else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let task = SchemeTask(task: urlSchemeTask)
        let zim = AlmanacZimLibrary.shared()
        Self.queue.async {
            let resource = Self.read(zim: zim, archiveID: archiveID, path: path)
            DispatchQueue.main.async {
                guard self.stopped.remove(ObjectIdentifier(task.task)) == nil else { return }
                guard let resource else {
                    task.task.didFailWithError(URLError(.fileDoesNotExist))
                    return
                }
                let mime = resource.mime.components(separatedBy: ";").first ?? resource.mime
                let headers = Self.responseHeaders(mime: mime, length: resource.data.count)
                task.task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
                task.task.didReceive(resource.data)
                task.task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(urlSchemeTask))
    }

    /// What a Library page may load: anything from the archive, inline and eval'd scripts and
    /// styles (Wikipedia and Kiwix pages use them), data: and blob: URLs, and nothing else, so no
    /// script on the page can reach the network or any other scheme.
    nonisolated static let contentSecurityPolicy =
        "default-src zim: data: blob: 'unsafe-inline' 'unsafe-eval'; connect-src zim: data: blob:; img-src zim: data: blob:; "
        + "media-src zim: data: blob:; font-src zim: data:; frame-src zim:; object-src 'none'; base-uri zim:; form-action 'none'"

    /// Types a browser renders as a document of its own, which get the policy. Subresources don't need it.
    nonisolated static let documentTypes: Set<String> = ["text/html", "application/xhtml+xml", "image/svg+xml"]

    /// Text and scripts are read as UTF-8; everything else has no charset.
    nonisolated static func isUTF8(_ mime: String) -> Bool {
        mime.hasPrefix("text") || mime.hasSuffix("javascript")
    }

    /// The headers for a 200 answer with `length` bytes of `mime` (without parameters).
    nonisolated static func responseHeaders(mime: String, length: Int) -> [String: String] {
        var headers = ["Content-Type": isUTF8(mime) ? mime + "; charset=utf-8" : mime, "Content-Length": "\(length)"]
        if documentTypes.contains(mime.lowercased()) { headers["Content-Security-Policy"] = contentSecurityPolicy }
        return headers
    }

    private nonisolated static func read(zim: AlmanacZimLibrary, archiveID: String, path: String) -> Resource? {
        guard let archive = zim.archive(withID: archiveID) else { return nil }
        // Links written with escapes the page didn't need (`%C3%A9` for é) still resolve.
        var content = archive.content(atPath: path)
        if content == nil, let decoded = path.removingPercentEncoding, decoded != path {
            content = archive.content(atPath: decoded)
        }
        return content.map { Resource(data: $0.data, mime: $0.mimeType) }
    }
}
