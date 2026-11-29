import Foundation
import WebKit

/// Sert les pages internes nova:// depuis les ressources de l'application.
final class NovaSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = NovaSchemeHandler()
    static let pageMap = ["newtab": "newtab.html", "private": "newtab.html", "settings": "settings.html", "history": "library.html",
                          "bookmarks": "library.html", "downloads": "library.html", "setup": "setup.html", "warning": "warning.html"]
    static let mime = ["html": "text/html", "js": "text/javascript", "css": "text/css", "svg": "image/svg+xml", "png": "image/png", "json": "application/json"]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let path = url.path
        let file = (path.isEmpty || path == "/") ? NovaSchemeHandler.pageMap[url.host ?? ""] : (path as NSString).lastPathComponent
        guard let name = file, !name.contains(".."), let data = Resources.data("pages/" + name) else {
            task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist)); return
        }
        let ext = (name as NSString).pathExtension
        let headers = ["Content-Type": (NovaSchemeHandler.mime[ext] ?? "application/octet-stream") + (ext == "html" || ext == "js" || ext == "css" ? "; charset=utf-8" : ""),
                       "Content-Security-Policy": "default-src 'self' nova:; script-src 'self' nova: 'unsafe-inline'; style-src 'self' nova: 'unsafe-inline'; img-src * data: blob:"]
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(resp); task.didReceive(data); task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// Intermédiaire faible pour éviter les cycles de rétention avec WKUserContentController.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    weak var target: AnyObject?
    init(_ t: AnyObject) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        (target as? WKScriptMessageHandler)?.userContentController(c, didReceive: m)
    }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        if let t = target as? WKScriptMessageHandlerWithReply { t.userContentController(c, didReceive: m, replyHandler: replyHandler) } else { replyHandler(nil, "indisponible") }
    }
}

/// Pont NOVA : seules les pages nova:// (cadre principal) peuvent l'appeler.
final class BridgeHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var tab: BrowserWindowController?
    var isSetup = false
    init(tab: BrowserWindowController?) { self.tab = tab }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == "nova",
              let body = message.body as? [String: Any], let method = body["method"] as? String else { replyHandler(nil, "refusé"); return }
        var args: [String: Any] = [:]
        if let a = body["args"] as? String, let d = a.data(using: .utf8), let v = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { args = v }
        AppController.shared.handle(method: method, args: args, from: tab) { result in replyHandler(jsonString(result), nil) }
    }
}

/// Scripts injectés dans les pages Web (monde de la page, début du document).
enum PageScripts {
    static func common(css: String) -> String {
        let cfg: [String: Any] = ["gpc": Store.shared.bool("doNotTrack"), "popups": Store.shared.bool("popups"), "css": css]
        return """
        (function(){
          if (window.__novaPage) return; window.__novaPage = 1;
          var CFG = \(jsonString(cfg));
          var post = function (m) { try { window.webkit.messageHandlers.novaStats.postMessage(m); } catch (e) {} };
          window.__novaReport = function (k, n) { post({ k: k, n: n || 1 }); };
          if (CFG.gpc) { try { Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', { get: function () { return true; }, configurable: true }); } catch (e) {} }
          if (CFG.popups) {
            var open = window.open;
            window.open = function () { var ua = navigator.userActivation; if (ua && !ua.isActive) { window.__novaReport('popups', 1); return null; } return open.apply(this, arguments); };
          }
          if (CFG.css) {
            var add = function () { var s = document.createElement('style'); s.id = 'nova-cosmetic'; s.textContent = CFG.css; (document.head || document.documentElement).appendChild(s); };
            if (document.documentElement) add(); else document.addEventListener('readystatechange', add, { once: true });
          }
          var q = [], t = null;
          function flush() { post({ k: 'urls', urls: q.splice(0, 300) }); t = null; }
          function rep(u) { try { if (!u || typeof u !== 'string') return; u = new URL(u, location.href).href; if (u.indexOf('http') !== 0) return; q.push(u); if (!t) t = setTimeout(flush, 700); } catch (e) {} }
          window.addEventListener('error', function (e) { var el = e.target; if (el && el !== window && el.tagName) rep(el.currentSrc || el.src || el.href); }, true);
          var of = window.fetch;
          if (of) window.fetch = function (input) { var u = typeof input === 'string' ? input : (input && input.url); return of.apply(this, arguments).catch(function (err) { rep(u); throw err; }); };
          var xo = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function (m, u) { try { this.addEventListener('error', function () { rep(String(u)); }); } catch (e) {} return xo.apply(this, arguments); };
        })();
        """
    }
    static func youtube() -> String {
        "window.__NOVA_YT_RULES__ = \(jsonString(Blocker.shared.youtube));\n" + Resources.text("scripts/youtube.js")
    }
}
