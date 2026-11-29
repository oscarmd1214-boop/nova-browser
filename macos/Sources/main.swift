import AppKit
import WebKit

final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let shared = AppController()
    var tabs: [BrowserWindowController] = []
    weak var lastActive: BrowserWindowController?
    private var setupWindow: NSWindow?
    private var setupWebView: WKWebView?
    private var setupBridge: BridgeHandler?
    private var privateStore: WKWebsiteDataStore?
    private var closedTabs: [(String, String)] = []
    private var sessionTimer: Timer?
    private var restoring = false
    var rulesGeneration = 0
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"

    // MARK: Cycle de vie
    func applicationDidFinishLaunching(_ n: Notification) {
        I18n.load()
        applyTheme()
        buildMenu()
        Blocker.shared.load()
        Blocker.shared.prepare()
        if !Store.shared.bool("setupDone") { showSetup() }
        else { Blocker.shared.prepare { self.restoreSession() } }
        if let t = ProcessInfo.processInfo.environment["NOVA_SELFTEST"] { SelfTest.run(phase: t) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && setupWindow == nil { newTab(url: nil, isPrivate: false, from: nil) }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        saveSession()
        Store.shared.flushAll()
        if Store.shared.bool("clearOnExit") {
            Store.shared.history = []; Store.shared.session = ["tabs": [], "active": 0]; Store.shared.flushAll()
            WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }

    func privateDataStore() -> WKWebsiteDataStore {
        if privateStore == nil { privateStore = .nonPersistent() }
        return privateStore!
    }

    func applyTheme() {
        switch Store.shared.string("theme") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    // MARK: Assistant de configuration
    func showSetup() {
        if let w = setupWindow { w.makeKeyAndOrderFront(nil); return }
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(NovaSchemeHandler.shared, forURLScheme: "nova")
        let b = BridgeHandler(tab: nil); b.isSetup = true
        cfg.userContentController.addScriptMessageHandler(WeakMessageHandler(b), contentWorld: .page, name: "nova")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.title = "NOVA Setup"
        w.contentView = wv
        w.minSize = NSSize(width: 640, height: 560)
        w.center()
        w.delegate = self
        w.isReleasedWhenClosed = false
        wv.load(URLRequest(url: URL(string: "nova://setup/")!))
        setupWindow = w; setupWebView = wv; setupBridge = b
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowWillClose(_ n: Notification) {
        guard (n.object as? NSWindow) === setupWindow else { return }
        setupWindow = nil; setupWebView = nil; setupBridge = nil
        if tabs.isEmpty {
            if !Store.shared.bool("setupDone") { NSApp.terminate(nil) } else { Blocker.shared.prepare { self.restoreSession() } }
        }
    }

    // MARK: Onglets
    @discardableResult
    func newTab(url: URL?, isPrivate: Bool, from: BrowserWindowController?, background: Bool = false, configuration: WKWebViewConfiguration? = nil, lazyTitle: String? = nil) -> BrowserWindowController {
        let target = url ?? (configuration == nil ? URL(string: isPrivate ? "nova://private/" : "nova://newtab/") : nil)
        let c = BrowserWindowController(configuration: configuration, url: target, isPrivate: isPrivate, lazyTitle: lazyTitle)
        tabs.append(c)
        let anchor = (from?.isPrivate == isPrivate ? from : nil) ?? tabs.last(where: { $0 !== c && $0.isPrivate == isPrivate && $0.window?.isVisible == true })
        if let aw = anchor?.window, let w = c.window {
            aw.addTabbedWindow(w, ordered: .above)
            if background { aw.makeKeyAndOrderFront(nil) } else { w.makeKeyAndOrderFront(nil) }
        } else {
            if tabs.count == 1 { c.window?.center() }
            c.window?.makeKeyAndOrderFront(nil)
        }
        if url == nil && configuration == nil && !background { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { c.focusAddress(nil) } }
        saveSessionSoon()
        return c
    }
    func tabClosed(_ c: BrowserWindowController) {
        if !c.isPrivate, let u = c.webView.url?.absoluteString, !u.isEmpty { closedTabs.append((u, c.webView.title ?? "")) }
        tabs.removeAll { $0 === c }
        if c.isPrivate && !tabs.contains(where: { $0.isPrivate }) {
            privateStore?.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
            privateStore = nil
            DownloadManager.shared.clearPrivate()
        }
        saveSessionSoon()
    }
    var current: BrowserWindowController? {
        if let w = NSApp.keyWindow, let c = tabs.first(where: { $0.window === w }) { return c }
        return lastActive ?? tabs.last
    }
    @discardableResult
    func openInternal(_ page: String, from: BrowserWindowController?) -> BrowserWindowController {
        let prefix = "nova://\(page)"
        if let ex = tabs.first(where: { $0.webView.url?.absoluteString.hasPrefix(prefix) == true }) { ex.window?.makeKeyAndOrderFront(nil); return ex }
        let url = URL(string: prefix + "/")!
        if let c = from ?? current, !c.isPrivate, (c.webView.url?.absoluteString ?? "").hasPrefix("nova://newtab") { c.load(url); return c }
        return newTab(url: url, isPrivate: false, from: (from ?? current).flatMap { $0.isPrivate ? nil : $0 })
    }

    // MARK: Session
    func saveSessionSoon() {
        if restoring { return }
        sessionTimer?.invalidate()
        sessionTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in self?.saveSession() }
    }
    func orderedTabs(private p: Bool) -> [BrowserWindowController] {
        var out: [BrowserWindowController] = []
        var seen = Set<ObjectIdentifier>()
        for c in tabs where c.isPrivate == p {
            guard !seen.contains(ObjectIdentifier(c)) else { continue }
            let group = c.window?.tabbedWindows ?? [c.window].compactMap { $0 }
            for w in group { if let t = tabs.first(where: { $0.window === w }), !seen.contains(ObjectIdentifier(t)) { seen.insert(ObjectIdentifier(t)); out.append(t) } }
            if !seen.contains(ObjectIdentifier(c)) { seen.insert(ObjectIdentifier(c)); out.append(c) }
        }
        return out
    }
    func saveSession() {
        if restoring { return }
        let list = orderedTabs(private: false).filter { !$0.currentURLString.hasPrefix("nova://setup") && !$0.currentURLString.hasPrefix("nova://warning") && !$0.currentURLString.isEmpty }
        let entries = list.map { ["url": $0.currentURLString, "title": $0.webView.title ?? $0.pendingTitle] }
        let active = list.firstIndex { $0.window?.isKeyWindow == true || $0 === lastActive } ?? 0
        Store.shared.session = ["tabs": entries, "active": active]
    }
    func restoreSession() {
        guard tabs.isEmpty else { return }
        let s = Store.shared.session
        let saved = (s["tabs"] as? [[String: Any]]) ?? []
        let active = s["active"] as? Int ?? 0
        if Store.shared.bool("restoreTabs") && !Store.shared.bool("clearOnExit") && !saved.isEmpty {
            restoring = true
            var first: BrowserWindowController?
            var activeTab: BrowserWindowController?
            for (i, e) in saved.enumerated() {
                guard let u = URL(string: e["url"] as? String ?? "") else { continue }
                let c = newTab(url: u, isPrivate: false, from: first, background: true, lazyTitle: i == active ? nil : (e["title"] as? String ?? ""))
                if first == nil { first = c }
                if i == active { activeTab = c }
            }
            restoring = false
            (activeTab ?? first)?.window?.makeKeyAndOrderFront(nil)
            if tabs.isEmpty { newTab(url: nil, isPrivate: false, from: nil) }
        } else {
            newTab(url: nil, isPrivate: false, from: nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Évènements vers les pages internes
    func broadcast(_ name: String, _ data: Any?) {
        let js = "window.Nova && Nova._emit(\(jsonString(name)), \(jsonString(jsonString(data))))"
        for c in tabs where c.webView.url?.scheme == "nova" { c.webView.evaluateJavaScript(js) }
        setupWebView?.evaluateJavaScript(js)
    }
    private var statsPending = false
    func statsChanged() {
        if statsPending { return }
        statsPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.statsPending = false; self.broadcast("stats", Store.shared.stats) }
    }
    func refreshToolbars() { tabs.forEach { $0.refreshToolbar() } }
    func toast(_ text: String) { current?.showToast(text) }
    func setAllowed(host: String, allowed: Bool) {
        let h = host.lowercased().replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        guard !h.isEmpty else { return }
        var l = Store.shared.allowlist.filter { $0 != h }
        if allowed { l.append(h) }
        Store.shared.allowlist = l
        rulesGeneration += 1
        refreshToolbars()
    }

    // MARK: Pont NOVA
    func state() -> [String: Any] {
        let arch: String = {
            #if arch(arm64)
            return "Apple Silicon (arm64)"
            #else
            return "Intel (x86_64)"
            #endif
        }()
        return ["platform": "macos", "platformLabel": "macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).\(ProcessInfo.processInfo.operatingSystemVersion.minorVersion) · \(arch)",
                "version": version, "engine": "WebKit (WKWebView)", "settings": Store.shared.settings, "strings": I18n.strings, "languages": I18n.languages,
                "stats": Store.shared.stats, "favorites": Store.shared.bookmarks, "recent": Store.shared.recent(),
                "filters": ["generated": Blocker.shared.generated, "rules": Blocker.shared.ruleCount], "dataPath": Store.shared.dir.path]
    }
    static let settingKeys = Set(Store.defaultSettings.keys).subtracting(["customBackground"])
    func applySettings(_ changed: [String: Any]) {
        var s = Store.shared.settings
        for (k, v) in changed where AppController.settingKeys.contains(k) { s[k] = v }
        Store.shared.settings = s
        if changed["theme"] != nil { applyTheme() }
        if changed["language"] != nil { I18n.load(); buildMenu() }
        if !Set(changed.keys).isDisjoint(with: ["adblock", "trackers", "youtube", "cookies", "popups", "doNotTrack"]) { rulesGeneration += 1 }
        broadcast("settings", Store.shared.settings)
        refreshToolbars()
    }

    func handle(method: String, args a: [String: Any], from tab: BrowserWindowController?, reply: @escaping (Any?) -> Void) {
        let st = Store.shared
        func idArg() -> Int { (a["id"] as? Int) ?? Int((a["id"] as? Double) ?? -1) }
        switch method {
        case "getState": reply(state())
        case "setSettings": applySettings(a); reply(st.settings)
        case "completeSetup":
            var c = a; c["setupDone"] = true
            applySettings(c); st.settingsFile.saveNow()
            reply(st.settings)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.setupWindow?.close()
                if self.tabs.isEmpty { Blocker.shared.prepare { self.restoreSession() } }
            }
        case "getHistory":
            let q = (a["q"] as? String ?? "").lowercased()
            let limit = a["limit"] as? Int ?? 500
            reply(Array(st.history.filter { q.isEmpty || ((($0["title"] as? String) ?? "") + " " + (($0["url"] as? String) ?? "")).lowercased().contains(q) }.prefix(limit)))
        case "deleteHistory": let id = idArg(); st.history = st.history.filter { ($0["id"] as? Int) != id }; reply(true)
        case "clearHistory": st.history = []; st.historyFile.saveNow(); closedTabs = []; reply(true)
        case "getBookmarks": reply(st.bookmarks)
        case "addBookmark":
            if let u = a["url"] as? String, u.hasPrefix("http") { st.bookmarks = st.bookmarks + [["id": Int(Date().timeIntervalSince1970 * 1000), "title": String((a["title"] as? String ?? "").prefix(200)), "url": u]] }
            reply(st.bookmarks)
        case "removeBookmark": let id = idArg(); st.bookmarks = st.bookmarks.filter { ($0["id"] as? Int) != id }; reply(st.bookmarks)
        case "updateBookmark":
            let id = idArg()
            if let u = a["url"] as? String, u.hasPrefix("http") { st.bookmarks = st.bookmarks.map { var b = $0; if (b["id"] as? Int) == id { b["title"] = a["title"] as? String ?? ""; b["url"] = u }; return b } }
            reply(st.bookmarks)
        case "getDownloads": reply(DownloadManager.shared.all)
        case "clearDownloads": DownloadManager.shared.clear(); reply(true)
        case "downloadAction": DownloadManager.shared.action(id: idArg(), action: a["action"] as? String ?? ""); reply(true)
        case "getStats": reply(st.stats)
        case "resetStats": st.stats = ["ads": 0, "trackers": 0, "youtube": 0, "popups": 0]; reply(st.stats)
        case "updateFilters":
            Blocker.shared.update { err in
                self.rulesGeneration += 1
                if let e = err { reply(["ok": false, "error": e.localizedDescription]) }
                else { reply(["ok": true, "filters": ["generated": Blocker.shared.generated, "rules": Blocker.shared.ruleCount]]) }
            }
        case "getAllowlist": reply(st.allowlist)
        case "setAllowed": setAllowed(host: a["host"] as? String ?? "", allowed: a["allowed"] as? Bool ?? false); reply(st.allowlist)
        case "clearData":
            var types = Set<String>()
            if a["history"] as? Bool == true { st.history = []; st.historyFile.saveNow(); closedTabs = [] }
            if a["cookies"] as? Bool == true { types.formUnion(WKWebsiteDataStore.allWebsiteDataTypes()) }
            if a["cache"] as? Bool == true { types.formUnion([WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]) }
            if types.isEmpty { reply(true) } else { WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { reply(true) } }
        case "restartSetup":
            var s = st.settings; s["setupDone"] = false; st.settings = s; st.settingsFile.saveNow()
            showSetup(); reply(true)
        case "openUrl":
            if let u = urlFromInput(a["url"] as? String ?? "") {
                if a["newTab"] as? Bool == true || tab == nil { newTab(url: u, isPrivate: tab?.isPrivate ?? false, from: tab) } else { tab?.load(u) }
            }
            reply(true)
        case "setBackground":
            guard let d = a["data"] as? String, d.hasPrefix("data:image/"), d.count < 6_000_000 else { reply(nil); return }
            var s = st.settings; s["customBackground"] = d; s["background"] = "custom"; st.settings = s
            broadcast("settings", st.settings); reply(st.settings)
        case "proceedUnsafe":
            if let s = a["url"] as? String, let u = URL(string: s), u.scheme?.hasPrefix("http") == true {
                Blocker.shared.bypass.insert((u.host ?? "").lowercased()); tab?.load(u)
            }
            reply(true)
        default: reply(nil)
        }
    }

    // MARK: Actions de menu
    @objc func newTabMenu(_ s: Any?) { newTab(url: nil, isPrivate: current?.isPrivate ?? false, from: current) }
    @objc func newWindow(_ s: Any?) {
        let c = BrowserWindowController(url: URL(string: "nova://newtab/"), isPrivate: false)
        tabs.append(c); c.window?.tabbingMode = .disallowed; c.window?.makeKeyAndOrderFront(nil); c.window?.tabbingMode = .preferred
    }
    @objc func newPrivateWindow(_ s: Any?) { newTab(url: nil, isPrivate: true, from: tabs.last(where: { $0.isPrivate })) }
    @objc func reopenClosedTab(_ s: Any?) { if let (u, _) = closedTabs.popLast(), let url = URL(string: u) { newTab(url: url, isPrivate: false, from: current) } }
    @objc func showHistory(_ s: Any?) { openInternal("history", from: current) }
    @objc func showBookmarks(_ s: Any?) { openInternal("bookmarks", from: current) }
    @objc func showDownloadsMenu(_ s: Any?) { openInternal("downloads", from: current) }
    @objc func showSettings(_ s: Any?) { openInternal("settings", from: current) }
    @objc func updateFiltersMenu(_ s: Any?) { handle(method: "updateFilters", args: [:], from: nil) { _ in self.toast(L("settings.filters.ok")) } }

    func buildMenu() {
        let main = NSMenu()
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key); i.keyEquivalentModifierMask = mods; i.target = target; return i
        }
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let m = NSMenu(title: title); items.forEach { m.addItem($0) }
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.submenu = m; return i
        }
        let en = Store.shared.string("language") == "en"
        main.addItem(menu("NOVA Browser", [
            item(en ? "About NOVA Browser" : "À propos de NOVA Browser", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item(L("ui.settings") + "…", #selector(showSettings(_:)), ",", target: self),
            item(L("settings.filters.update"), #selector(updateFiltersMenu(_:)), "", target: self),
            .separator(),
            item(en ? "Hide NOVA Browser" : "Masquer NOVA Browser", #selector(NSApplication.hide(_:)), "h"),
            item(en ? "Hide Others" : "Masquer les autres", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item(L("ui.quit"), #selector(NSApplication.terminate(_:)), "q")
        ]))
        main.addItem(menu(en ? "File" : "Fichier", [
            item(L("ui.newTab"), #selector(newTabMenu(_:)), "t", target: self),
            item(en ? "New Window" : "Nouvelle fenêtre", #selector(newWindow(_:)), "n", target: self),
            item(L("ui.newPrivateTab"), #selector(newPrivateWindow(_:)), "n", [.command, .shift], target: self),
            item(L("ui.reopenTab"), #selector(reopenClosedTab(_:)), "t", [.command, .shift], target: self),
            item(en ? "Open Location…" : "Ouvrir l'adresse…", #selector(BrowserWindowController.focusAddress(_:)), "l"),
            .separator(),
            item(L("ui.closeTab"), #selector(NSWindow.performClose(_:)), "w"),
            item(L("ui.print"), #selector(BrowserWindowController.printPage(_:)), "p")
        ]))
        main.addItem(menu(en ? "Edit" : "Édition", [
            item(en ? "Undo" : "Annuler", Selector(("undo:")), "z"), item(en ? "Redo" : "Rétablir", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item(L("ctx.cut"), #selector(NSText.cut(_:)), "x"), item(L("ctx.copy"), #selector(NSText.copy(_:)), "c"),
            item(L("ctx.paste"), #selector(NSText.paste(_:)), "v"), item(L("ctx.selectAll"), #selector(NSText.selectAll(_:)), "a"), .separator(),
            item(L("ui.findInPage") + "…", #selector(BrowserWindowController.showFind(_:)), "f"),
            item(en ? "Find Next" : "Rechercher le suivant", #selector(BrowserWindowController.findNext(_:)), "g"),
            item(en ? "Find Previous" : "Rechercher le précédent", #selector(BrowserWindowController.findPrevious(_:)), "g", [.command, .shift])
        ]))
        main.addItem(menu(en ? "View" : "Présentation", [
            item(L("ui.reload"), #selector(BrowserWindowController.reloadPage(_:)), "r"),
            item(en ? "Reload from origin" : "Recharger sans le cache", #selector(BrowserWindowController.reloadFromOrigin(_:)), "r", [.command, .option]),
            .separator(),
            item(L("ui.zoomIn"), #selector(BrowserWindowController.zoomIn(_:)), "+"), item(L("ui.zoomOut"), #selector(BrowserWindowController.zoomOut(_:)), "-"),
            item(L("ui.zoomReset"), #selector(BrowserWindowController.actualSize(_:)), "0"), .separator(),
            item(en ? "Show All Tabs" : "Afficher tous les onglets", #selector(NSWindow.toggleTabOverview(_:)), "\\", [.command, .shift]),
            item(L("ui.fullscreen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        ]))
        main.addItem(menu(L("ui.history"), [
            item(L("ui.back"), #selector(BrowserWindowController.goBack(_:)), "["), item(L("ui.forward"), #selector(BrowserWindowController.goForward(_:)), "]"),
            item(L("ui.home"), #selector(BrowserWindowController.goHome(_:)), "h", [.command, .shift]), .separator(),
            item(en ? "Show History" : "Afficher l'historique", #selector(showHistory(_:)), "y", target: self),
            item(L("ui.downloads"), #selector(showDownloadsMenu(_:)), "l", [.command, .option], target: self)
        ]))
        main.addItem(menu(L("ui.bookmarks"), [
            item(L("ui.addBookmark"), #selector(BrowserWindowController.toggleBookmark(_:)), "d"),
            item(en ? "Show Favorites" : "Afficher les favoris", #selector(showBookmarks(_:)), "b", [.command, .option], target: self)
        ]))
        let win = menu(en ? "Window" : "Fenêtre", [
            item(en ? "Minimize" : "Placer dans le Dock", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
            item(en ? "Show Previous Tab" : "Afficher l'onglet précédent", #selector(NSWindow.selectPreviousTab(_:)), "\u{9}", [.control, .shift]),
            item(en ? "Show Next Tab" : "Afficher l'onglet suivant", #selector(NSWindow.selectNextTab(_:)), "\u{9}", [.control])
        ])
        main.addItem(win)
        NSApp.windowsMenu = win.submenu
        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.delegate = AppController.shared
app.run()
