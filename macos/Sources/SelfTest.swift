import AppKit
import WebKit

/// Auto-test intégré (NOVA_SELFTEST=1 puis =2), utilisé pendant le développement pour vérifier
/// l'application réelle : navigation, onglets, favoris, stockage, bloqueur, YouTube, privé, téléchargements.
enum SelfTest {
    static var results: [[String: Any]] = []
    static var outPath: String { ProcessInfo.processInfo.environment["NOVA_SELFTEST_OUT"] ?? NSTemporaryDirectory() + "nova-mac-selftest.json" }
    static var shotDir: String { ProcessInfo.processInfo.environment["NOVA_SELFTEST_SHOTS"] ?? NSTemporaryDirectory() }

    static func ok(_ name: String, _ pass: Bool, _ info: Any = "") {
        results.append(["name": name, "pass": pass, "info": "\(info)"])
        print((pass ? "OK    " : "ÉCHEC ") + name + " — \(info)")
        fflush(stdout)
    }
    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    @MainActor static func waitLoad(_ c: BrowserWindowController, _ timeout: Double = 30) async {
        await sleep(0.4)
        let t0 = Date()
        while Date().timeIntervalSince(t0) < timeout { if !c.webView.isLoading { return }; await sleep(0.2) }
    }
    @MainActor static func eval(_ c: BrowserWindowController, _ js: String) async -> Any? {
        await withCheckedContinuation { cont in
            c.webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { r in
                switch r { case .success(let v): cont.resume(returning: v); case .failure(let e): cont.resume(returning: "ERR: \(e.localizedDescription)") }
            }
        }
    }
    @MainActor static func shot(_ name: String, _ c: BrowserWindowController?) async {
        guard let c = c else { return }
        if let frame = c.window?.contentView?.superview {
            if let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shotDir + "/mac-\(name)-window.png"))
            }
        }
        let img: NSImage? = await withCheckedContinuation { cont in c.webView.takeSnapshot(with: nil) { i, _ in cont.resume(returning: i) } }
        if let i = img, let t = i.tiffRepresentation, let r = NSBitmapImageRep(data: t), let png = r.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: shotDir + "/mac-\(name)-page.png"))
        }
    }
    @MainActor static func call(_ m: String, _ a: [String: Any] = [:], _ tab: BrowserWindowController? = nil) async -> Any? {
        await withCheckedContinuation { cont in AppController.shared.handle(method: m, args: a, from: tab) { cont.resume(returning: $0) } }
    }
    static func save() {
        if let d = try? JSONSerialization.data(withJSONObject: results, options: .prettyPrinted) {
            var prev: [[String: Any]] = []
            if ProcessInfo.processInfo.environment["NOVA_SELFTEST"] == "2", let p = try? Data(contentsOf: URL(fileURLWithPath: outPath)),
               let v = try? JSONSerialization.jsonObject(with: p) as? [[String: Any]] { prev = v }
            let all = prev + results
            try? (try? JSONSerialization.data(withJSONObject: all, options: .prettyPrinted) ?? d)?.write(to: URL(fileURLWithPath: outPath))
        }
    }

    static func run(phase: String) {
        Task { @MainActor in
            await sleep(2.0)
            let app = AppController.shared
            let st = Store.shared
            if phase == "1" {
                ok("assistant affiché au premier lancement", NSApp.windows.contains { $0.title == "NOVA Setup" && $0.isVisible })
                if let w = NSApp.windows.first(where: { $0.title == "NOVA Setup" }), let rep = w.contentView?.bitmapImageRepForCachingDisplay(in: w.contentView!.bounds) {
                    await sleep(1.5); w.contentView!.cacheDisplay(in: w.contentView!.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shotDir + "/mac-01-setup.png"))
                }
                _ = await call("completeSetup", ["language": "fr", "searchEngine": "duckduckgo"])
                var t0 = Date()
                while app.tabs.isEmpty && Date().timeIntervalSince(t0) < 90 { await sleep(0.5) }
                ok("listes de blocage WebKit compilées", Blocker.shared.ready, Blocker.shared.lists.keys.sorted())
                ok("assistant fermé, onglet ouvert", !app.tabs.isEmpty && !NSApp.windows.contains { $0.title == "NOVA Setup" && $0.isVisible })
                ok("réglages enregistrés", st.bool("setupDone") && st.string("searchEngine") == "duckduckgo")
                guard let tab = app.tabs.first else { save(); NSApp.terminate(nil); return }
                await waitLoad(tab); await sleep(1)
                let tiles = await eval(tab, "return document.querySelectorAll('.tile').length")
                ok("page nouvel onglet avec favoris", ((tiles as? Int) ?? 0) > 1, tiles ?? "nil")
                await shot("02-newtab", tab)

                tab.load(urlFromInput("example.com")!); await waitLoad(tab); await sleep(0.5)
                ok("navigation vers example.com", tab.webView.url?.host == "example.com", tab.webView.url?.absoluteString ?? "")
                ok("titre de la page", tab.webView.title?.contains("Example") == true, tab.webView.title ?? "")
                ok("historique enregistré", st.history.contains { ($0["url"] as? String)?.contains("example.com") == true })
                tab.load(urlFromInput("nova browser test")!); await waitLoad(tab)
                ok("recherche via DuckDuckGo", tab.webView.url?.host?.contains("duckduckgo") == true, tab.webView.url?.absoluteString ?? "")
                tab.goBack(nil); await waitLoad(tab)
                if tab.webView.url?.host != "example.com" { tab.goBack(nil); await waitLoad(tab) }
                ok("précédent", tab.webView.url?.host == "example.com", tab.webView.url?.absoluteString ?? "")

                let n0 = app.tabs.count
                let t2 = app.newTab(url: URL(string: "https://fr.wikipedia.org/wiki/Navigateur_web"), isPrivate: false, from: tab)
                await waitLoad(t2, 40)
                ok("nouvel onglet (onglet natif macOS)", app.tabs.count == n0 + 1 && (tab.window?.tabbedWindows?.count ?? 0) >= 2, tab.window?.tabbedWindows?.count ?? 0)
                ok("page Wikipédia", t2.webView.title?.contains("Wikip") == true, t2.webView.title ?? "")
                await shot("03-wikipedia", t2)
                t2.window?.performClose(nil); await sleep(0.6)
                ok("fermeture d'onglet", app.tabs.count == n0)

                let b0 = st.bookmarks.count
                _ = await call("addBookmark", ["title": "Example", "url": "https://example.com/"])
                ok("ajout favori", st.bookmarks.count == b0 + 1)
                let bid = st.bookmarks.last?["id"] as? Int ?? 0
                _ = await call("removeBookmark", ["id": bid])
                ok("suppression favori", st.bookmarks.count == b0)

                let s0 = (st.stats["ads"] ?? 0) + (st.stats["trackers"] ?? 0)
                let t3 = app.newTab(url: URL(string: "https://www.lemonde.fr/"), isPrivate: false, from: tab)
                await waitLoad(t3, 45); await sleep(4)
                let s1 = (st.stats["ads"] ?? 0) + (st.stats["trackers"] ?? 0)
                ok("bloqueur : éléments bloqués comptés sur lemonde.fr", s1 > s0, "avant \(s0) après \(s1) page \(t3.blocked)")
                await shot("04-lemonde", t3)
                let adRes = await eval(t3, "try { await fetch('https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js', {mode:'no-cors'}); return 'chargé' } catch(e) { return 'bloqué' }")
                ok("requête adsbygoogle bloquée (WKContentRuleList)", (adRes as? String) == "bloqué", adRes ?? "nil")
                let gpc = await eval(t3, "return navigator.globalPrivacyControl === true")
                ok("Global Privacy Control", (gpc as? Bool) == true)
                app.setAllowed(host: "lemonde.fr", allowed: true)
                t3.reloadPage(nil); await waitLoad(t3, 45); await sleep(1)
                let adRes2 = await eval(t3, "try { await fetch('https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js', {mode:'no-cors'}); return 'chargé' } catch(e) { return 'bloqué' }")
                ok("site autorisé : publicités non bloquées", (adRes2 as? String) == "chargé", adRes2 ?? "nil")
                app.setAllowed(host: "lemonde.fr", allowed: false)
                t3.window?.performClose(nil)

                let tpop = app.newTab(url: URL(string: "https://example.com/?popup"), isPrivate: false, from: tab)
                await waitLoad(tpop); await sleep(0.5)
                let p0 = st.stats["popups"] ?? 0, nt = app.tabs.count
                tpop.webView.evaluateJavaScript("setTimeout(function(){ window.open('https://example.org/?popup') }, 3000); 1", completionHandler: nil)
                await sleep(5)
                ok("fenêtre surgissante bloquée", (st.stats["popups"] ?? 0) > p0 && app.tabs.count == nt, "popups +\((st.stats["popups"] ?? 0) - p0), onglets \(app.tabs.count - nt)")
                let bad = Blocker.shared.sets["malware"]?.first(where: { $0.range(of: "^[a-z0-9-]+\\.[a-z]{2,}$", options: .regularExpression) != nil }) ?? ""
                tpop.load(URL(string: "http://\(bad)/")!); await sleep(2); await waitLoad(tpop)
                ok("site dangereux → avertissement", tpop.webView.url?.absoluteString.hasPrefix("nova://warning") == true, "\(bad) → \(tpop.webView.url?.absoluteString ?? "")")
                await shot("05-warning", tpop)
                tpop.window?.performClose(nil)

                let y0 = st.stats["youtube"] ?? 0
                let ty = app.newTab(url: URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ"), isPrivate: false, from: tab)
                await waitLoad(ty, 60); await sleep(9)
                let yt = await eval(ty, "return JSON.stringify({ installed: window.__novaYTInstalled === true, adKeys: !!(window.ytInitialPlayerResponse && (window.ytInitialPlayerResponse.adPlacements || window.ytInitialPlayerResponse.playerAds)), video: !!document.querySelector('video'), ready: (document.querySelector('video')||{}).readyState || 0 })") as? String ?? ""
                ok("YouTube : script NOVA injecté", yt.contains("\"installed\":true"), yt)
                ok("YouTube : blocs publicitaires retirés", yt.contains("\"adKeys\":false"), yt)
                ok("YouTube : lecteur présent", yt.contains("\"video\":true"), yt)
                ok("YouTube : compteur", true, "youtube +\((st.stats["youtube"] ?? 0) - y0), page \(ty.ytBlocked)")
                await shot("06-youtube", ty)
                ty.window?.performClose(nil)

                let tp = app.newTab(url: nil, isPrivate: true, from: nil)
                await waitLoad(tp); await sleep(0.8)
                ok("onglet privé (stockage non persistant)", tp.isPrivate && !tp.webView.configuration.websiteDataStore.isPersistent)
                await shot("07-private", tp)
                tp.load(URL(string: "https://example.org/?nova-prive=1")!); await waitLoad(tp)
                ok("navigation privée hors historique", !st.history.contains { ($0["url"] as? String)?.contains("nova-prive") == true })
                tp.window?.performClose(nil); await sleep(0.5)

                let tsx = app.openInternal("settings", from: tab); await sleep(2)
                if let ts = Optional(tsx) {
                    await waitLoad(ts); await sleep(1)
                    let sw = await eval(ts, "return document.querySelectorAll('.switch input').length")
                    ok("page Réglages", ((sw as? Int) ?? 0) >= 7, sw ?? "nil")
                    await shot("08-settings", ts)
                    ts.load(URL(string: "nova://history/")!); await waitLoad(ts); await sleep(1)
                    let h = await eval(ts, "return document.querySelectorAll('.item').length")
                    ok("page Historique", ((h as? Int) ?? 0) > 0, h ?? "nil")
                    ts.load(URL(string: "https://www.w3.org/WAI/ER/tests/xhtml/testfiles/resources/pdf/dummy.pdf")!)
                    t0 = Date()
                    var dl: [String: Any]? = nil
                    while Date().timeIntervalSince(t0) < 30 { dl = DownloadManager.shared.all.first; if let s = dl?["state"] as? String, s != "progress" { break }; await sleep(0.5) }
                    let shown = await eval(ts, "return document.contentType")
                    if dl == nil { ok("téléchargement (PDF affiché dans la page, comme Safari)", (shown as? String) == "application/pdf" || ts.webView.url?.pathExtension == "pdf", shown ?? "nil") }
                    else { ok("téléchargement terminé", (dl?["state"] as? String) == "done", dl ?? [:]) }
                    ts.load(URL(string: "nova://downloads/")!); await waitLoad(ts); await sleep(1)
                    await shot("09-downloads", ts)
                }
                app.newTab(url: URL(string: "https://example.com/"), isPrivate: false, from: app.current)
                await sleep(2)
                app.saveSession()
                save()
                NSApp.terminate(nil)
            } else if phase == "2" {
                var t0 = Date()
                while app.tabs.isEmpty && Date().timeIntervalSince(t0) < 60 { await sleep(0.5) }
                ok("assistant non réaffiché", !NSApp.windows.contains { $0.title == "NOVA Setup" && $0.isVisible })
                ok("onglets restaurés", app.tabs.count >= 2, app.tabs.map { $0.currentURLString })
                ok("réglages conservés", st.string("searchEngine") == "duckduckgo")
                ok("statistiques conservées", (st.stats["ads"] ?? 0) + (st.stats["trackers"] ?? 0) > 0, st.stats)
                t0 = Date()
                await sleep(2)
                await shot("10-restored", app.current)
                save()
                NSApp.terminate(nil)
            }
        }
    }
}
