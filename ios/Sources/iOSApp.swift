import UIKit
import WebKit

// NOVA Browser pour iPhone et iPad (UIKit + WKWebView).
// Partage avec macOS : Store.swift, Strings.swift, Blocker.swift (copiés depuis ../macos/Sources par build-ios.sh)
// et les pages internes ../shared/pages (assistant NOVA Setup, nouvel onglet, réglages…).

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        I18n.load(); Blocker.shared.load(); Blocker.shared.prepare()
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting s: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Default", sessionRole: s.role); c.delegateClass = SceneDelegate.self; return c
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        w.rootViewController = BrowserViewController.shared
        w.makeKeyAndVisible()
        window = w
        BrowserViewController.shared.applyTheme()
        if let u = options.urlContexts.first?.url { BrowserViewController.shared.newTab(url: u) }
    }
    func scene(_ scene: UIScene, openURLContexts c: Set<UIOpenURLContext>) { if let u = c.first?.url { BrowserViewController.shared.newTab(url: u) } }
    func sceneDidEnterBackground(_ scene: UIScene) { BrowserViewController.shared.saveSession(); Store.shared.flushAll() }
}

/// Un onglet iOS.
final class IOSTab: NSObject {
    let webView: WKWebView
    let isPrivate: Bool
    var blocked = 0
    var snapshot: UIImage?
    var pendingURL: URL?
    init(isPrivate: Bool, configuration: WKWebViewConfiguration? = nil) {
        self.isPrivate = isPrivate
        let c = configuration ?? WKWebViewConfiguration()
        if configuration == nil {
            c.websiteDataStore = isPrivate ? BrowserViewController.privateStore : .default()
            c.setURLSchemeHandler(NovaSchemeHandler.shared, forURLScheme: "nova")
            c.preferences.javaScriptCanOpenWindowsAutomatically = false
            c.allowsInlineMediaPlayback = true
            c.applicationNameForUserAgent = "Version/26.0 Mobile/15E148 Safari/604.1"
        }
        c.userContentController = WKUserContentController()
        webView = WKWebView(frame: .zero, configuration: c)
        webView.allowsBackForwardNavigationGestures = true
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        super.init()
    }
}

final class BrowserViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, UITextFieldDelegate, WKScriptMessageHandlerWithReply, WKScriptMessageHandler {
    static let shared = BrowserViewController()
    static var privateStore: WKWebsiteDataStore = .nonPersistent()
    var tabs: [IOSTab] = []
    var current: IOSTab?
    private let container = UIView()
    private let bar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let field = UITextField()
    private let progress = UIProgressView(progressViewStyle: .bar)
    private var backItem: UIBarButtonItem!, fwdItem: UIBarButtonItem!, tabsItem: UIBarButtonItem!
    private let toolbar = UIToolbar()
    private var observers: [NSKeyValueObservation] = []
    private var setupVC: UIViewController?
    private var rulesKey: [ObjectIdentifier: String] = [:]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        for v in [container, bar] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        field.borderStyle = .none; field.backgroundColor = .tertiarySystemFill; field.layer.cornerRadius = 12; field.textAlignment = .center
        field.placeholder = L("newtab.placeholder"); field.keyboardType = .webSearch; field.autocapitalizationType = .none; field.autocorrectionType = .no
        field.returnKeyType = .go; field.clearButtonMode = .whileEditing; field.delegate = self
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1)); field.leftViewMode = .always
        backItem = UIBarButtonItem(image: UIImage(systemName: "chevron.backward"), style: .plain, target: self, action: #selector(goBack))
        fwdItem = UIBarButtonItem(image: UIImage(systemName: "chevron.forward"), style: .plain, target: self, action: #selector(goForward))
        tabsItem = UIBarButtonItem(image: UIImage(systemName: "square.on.square"), style: .plain, target: self, action: #selector(showTabs))
        let share = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), style: .plain, target: self, action: #selector(sharePage))
        let book = UIBarButtonItem(image: UIImage(systemName: "book"), style: .plain, target: self, action: #selector(showBookmarks))
        let menu = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: makeMenu())
        let flex = { UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil) }
        toolbar.items = [backItem, flex(), fwdItem, flex(), share, flex(), book, flex(), tabsItem, flex(), menu]
        toolbar.setBackgroundImage(UIImage(), forToolbarPosition: .any, barMetrics: .default); toolbar.setShadowImage(UIImage(), forToolbarPosition: .any)
        let stack = UIStackView(arrangedSubviews: [field, toolbar]); stack.axis = .vertical; stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false; progress.translatesAutoresizingMaskIntoConstraints = false
        bar.contentView.addSubview(stack); bar.contentView.addSubview(progress)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.topAnchor), container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor), container.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor), bar.trailingAnchor.constraint(equalTo: view.trailingAnchor), bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: bar.contentView.topAnchor, constant: 8), stack.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor, constant: -12), stack.bottomAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.bottomAnchor),
            field.heightAnchor.constraint(equalToConstant: 44),
            progress.topAnchor.constraint(equalTo: bar.contentView.topAnchor), progress.leadingAnchor.constraint(equalTo: bar.leadingAnchor), progress.trailingAnchor.constraint(equalTo: bar.trailingAnchor)
        ])
        if Store.shared.bool("setupDone") { Blocker.shared.prepare { self.restoreSession() } } else { DispatchQueue.main.async { self.showSetup() } }
    }

    func applyTheme() {
        let style: UIUserInterfaceStyle = ["light": .light, "dark": .dark][Store.shared.string("theme")] ?? .unspecified
        view.window?.overrideUserInterfaceStyle = style
    }

    // MARK: Onglets
    @discardableResult func newTab(url: URL?, isPrivate: Bool = false, configuration: WKWebViewConfiguration? = nil, lazy: Bool = false) -> IOSTab {
        let t = IOSTab(isPrivate: isPrivate, configuration: configuration)
        let ucc = t.webView.configuration.userContentController
        ucc.addScriptMessageHandler(WeakHandler(self), contentWorld: .page, name: "nova")
        ucc.add(WeakHandler(self), contentWorld: .page, name: "novaStats")
        t.webView.navigationDelegate = self; t.webView.uiDelegate = self
        tabs.append(t)
        let target = url ?? (configuration == nil ? URL(string: isPrivate ? "nova://private/" : "nova://newtab/") : nil)
        if lazy { t.pendingURL = target } else { show(t); if let u = target { load(u, in: t) } }
        return t
    }
    func show(_ t: IOSTab) {
        if let c = current, c !== t { c.snapshot = c.webView.snapshotView(afterScreenUpdates: false).flatMap { _ in UIGraphicsImageRenderer(bounds: c.webView.bounds).image { _ in c.webView.drawHierarchy(in: c.webView.bounds, afterScreenUpdates: false) } } }
        current = t
        container.subviews.forEach { $0.removeFromSuperview() }
        t.webView.frame = container.bounds; t.webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(t.webView)
        if let u = t.pendingURL { t.pendingURL = nil; load(u, in: t) }
        observers = [t.webView.observe(\.estimatedProgress) { [weak self] w, _ in self?.progress.setProgress(Float(w.estimatedProgress), animated: true); self?.progress.isHidden = w.estimatedProgress >= 1 },
                     t.webView.observe(\.url) { [weak self] _, _ in self?.refresh() }, t.webView.observe(\.canGoBack) { [weak self] _, _ in self?.refresh() }]
        overrideUserInterfaceStyle = t.isPrivate ? .dark : .unspecified
        refresh(); saveSession()
    }
    func close(_ t: IOSTab) {
        tabs.removeAll { $0 === t }
        t.webView.configuration.userContentController.removeAllScriptMessageHandlers()
        if t.isPrivate && !tabs.contains(where: { $0.isPrivate }) {
            BrowserViewController.privateStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
            BrowserViewController.privateStore = .nonPersistent()
        }
        if tabs.isEmpty { newTab(url: nil) } else if current === t { show(tabs.last!) }
        saveSession()
    }
    func load(_ url: URL, in t: IOSTab) { allowNova.insert(ObjectIdentifier(t.webView)); t.webView.load(URLRequest(url: url)) }
    private var allowNova = Set<ObjectIdentifier>()
    func tab(for w: WKWebView) -> IOSTab? { tabs.first { $0.webView === w } }

    func refresh() {
        guard let t = current else { return }
        backItem.isEnabled = t.webView.canGoBack; fwdItem.isEnabled = t.webView.canGoForward
        let u = t.webView.url?.absoluteString ?? t.pendingURL?.absoluteString ?? ""
        if !field.isFirstResponder {
            field.text = (u.hasPrefix("nova://newtab") || u.hasPrefix("nova://private")) ? "" : (u.hasPrefix("nova:") ? u : shortHost(u))
        }
        tabsItem.title = "\(tabs.count)"
    }

    // MARK: Session
    func saveSession() {
        let list = tabs.filter { !$0.isPrivate }
        Store.shared.session = ["tabs": list.map { ["url": $0.webView.url?.absoluteString ?? $0.pendingURL?.absoluteString ?? "", "title": $0.webView.title ?? ""] },
                                "active": list.firstIndex { $0 === current } ?? 0]
    }
    func restoreSession() {
        let s = Store.shared.session
        let saved = (s["tabs"] as? [[String: Any]]) ?? []
        if Store.shared.bool("restoreTabs") && !saved.isEmpty {
            for e in saved { if let u = URL(string: e["url"] as? String ?? ""), !u.absoluteString.isEmpty { newTab(url: u, lazy: true) } }
            if let t = tabs[safe: s["active"] as? Int ?? 0] ?? tabs.first { show(t) } else { newTab(url: nil) }
        } else { newTab(url: nil) }
    }

    // MARK: Barre d'adresse
    func textFieldDidBeginEditing(_ tf: UITextField) {
        tf.textAlignment = .left
        let u = current?.webView.url?.absoluteString ?? ""
        tf.text = (u.hasPrefix("nova://newtab") || u.hasPrefix("nova://private")) ? "" : u
        tf.selectAll(nil)
    }
    func textFieldDidEndEditing(_ tf: UITextField) { tf.textAlignment = .center; refresh() }
    func textFieldShouldReturn(_ tf: UITextField) -> Bool {
        if let u = urlFromInput(tf.text ?? ""), let t = current { load(u, in: t) }
        tf.resignFirstResponder(); return true
    }

    // MARK: Actions
    @objc func goBack() { current?.webView.goBack() }
    @objc func goForward() { current?.webView.goForward() }
    @objc func sharePage() {
        guard let u = current?.webView.url, u.scheme?.hasPrefix("http") == true else { return }
        let vc = UIActivityViewController(activityItems: [u], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = toolbar
        present(vc, animated: true)
    }
    @objc func showBookmarks() { openInternal("bookmarks") }
    @objc func showTabs() {
        let vc = TabsViewController(); vc.modalPresentationStyle = .fullScreen
        present(vc, animated: true)
    }
    func openInternal(_ p: String) { if let t = current { load(URL(string: "nova://\(p)/")!, in: t) } }
    private func makeMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: L("ui.newTab"), image: UIImage(systemName: "plus")) { [weak self] _ in self?.newTab(url: nil) },
            UIAction(title: L("ui.newPrivateTab"), image: UIImage(systemName: "hand.raised")) { [weak self] _ in self?.newTab(url: nil, isPrivate: true) },
            UIAction(title: L("ui.addBookmark"), image: UIImage(systemName: "star")) { [weak self] _ in self?.addBookmark() },
            UIAction(title: L("ui.history"), image: UIImage(systemName: "clock")) { [weak self] _ in self?.openInternal("history") },
            UIAction(title: L("ui.downloads"), image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in self?.openInternal("downloads") },
            UIAction(title: L("ui.shield.title"), image: UIImage(systemName: "shield.lefthalf.filled")) { [weak self] _ in self?.showShield() },
            UIAction(title: L("ui.settings"), image: UIImage(systemName: "gear")) { [weak self] _ in self?.openInternal("settings") }
        ])
    }
    func addBookmark() {
        guard let t = current, let u = t.webView.url?.absoluteString, u.hasPrefix("http") else { return }
        Store.shared.bookmarks = Store.shared.bookmarks + [["id": Int(Date().timeIntervalSince1970 * 1000), "title": t.webView.title ?? shortHost(u), "url": u]]
    }
    func showShield() {
        guard let t = current else { return }
        let host = shortHost(t.webView.url?.absoluteString)
        guard !host.isEmpty else { return }
        let allowed = Store.shared.isAllowlisted(host)
        let a = UIAlertController(title: L("ui.shield.title"), message: L("ui.shield.blockedHere", ["n": t.blocked]), preferredStyle: .actionSheet)
        a.addAction(UIAlertAction(title: allowed ? L("ui.shield.block") : L("ui.shield.allow"), style: .default) { _ in
            var l = Store.shared.allowlist.filter { $0 != host }; if !allowed { l.append(host) }; Store.shared.allowlist = l
            self.rulesKey = [:]; t.webView.reload()
        })
        a.addAction(UIAlertAction(title: L("common.cancel"), style: .cancel))
        a.popoverPresentationController?.sourceView = toolbar
        present(a, animated: true)
    }

    // MARK: NOVA Setup
    func showSetup() {
        let vc = UIViewController()
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(NovaSchemeHandler.shared, forURLScheme: "nova")
        cfg.userContentController.addScriptMessageHandler(WeakHandler(self), contentWorld: .page, name: "nova")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.isOpaque = false; wv.backgroundColor = .systemBackground
        vc.view = wv
        vc.modalPresentationStyle = .fullScreen; vc.isModalInPresentation = true
        wv.load(URLRequest(url: URL(string: "nova://setup/")!))
        setupVC = vc
        present(vc, animated: false)
    }

    // MARK: Pont NOVA
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.protocol == "nova", let body = m.body as? [String: Any], let method = body["method"] as? String else { replyHandler(nil, "refusé"); return }
        var args: [String: Any] = [:]
        if let a = body["args"] as? String, let d = a.data(using: .utf8), let v = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { args = v }
        handle(method, args, from: m.webView) { replyHandler(jsonString($0), nil) }
    }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.name == "novaStats", let b = m.body as? [String: Any], let k = b["k"] as? String, k == "youtube" || k == "popups", let w = m.webView, let t = tab(for: w) else { return }
        t.blocked += 1; if !t.isPrivate { Store.shared.count(k) }
    }
    func handle(_ method: String, _ a: [String: Any], from w: WKWebView?, reply: @escaping (Any?) -> Void) {
        let st = Store.shared
        let id = (a["id"] as? Int) ?? Int((a["id"] as? Double) ?? -1)
        switch method {
        case "getState":
            reply(["platform": "ios", "platformLabel": UIDevice.current.systemName + " " + UIDevice.current.systemVersion, "version": "1.0.0", "engine": "WebKit (WKWebView)",
                   "settings": st.settings, "strings": I18n.strings, "languages": I18n.languages, "stats": st.stats, "favorites": st.bookmarks, "recent": st.recent(),
                   "filters": ["generated": Blocker.shared.generated, "rules": Blocker.shared.ruleCount], "dataPath": st.dir.path])
        case "setSettings", "completeSetup":
            var s = st.settings
            for (k, v) in a where Store.defaultSettings[k] != nil && k != "customBackground" { s[k] = v }
            if method == "completeSetup" { s["setupDone"] = true }
            st.settings = s; st.settingsFile.saveNow()
            if a["language"] != nil { I18n.load() }
            applyTheme(); rulesKey = [:]
            reply(st.settings)
            if method == "completeSetup" { setupVC?.dismiss(animated: true) { self.setupVC = nil; Blocker.shared.prepare { if self.tabs.isEmpty { self.restoreSession() } } } }
        case "getHistory":
            let q = (a["q"] as? String ?? "").lowercased()
            reply(Array(st.history.filter { q.isEmpty || ((($0["title"] as? String) ?? "") + " " + (($0["url"] as? String) ?? "")).lowercased().contains(q) }.prefix(500)))
        case "deleteHistory": st.history = st.history.filter { ($0["id"] as? Int) != id }; reply(true)
        case "clearHistory": st.history = []; reply(true)
        case "getBookmarks": reply(st.bookmarks)
        case "addBookmark": if let u = a["url"] as? String, u.hasPrefix("http") { st.bookmarks = st.bookmarks + [["id": Int(Date().timeIntervalSince1970 * 1000), "title": a["title"] as? String ?? "", "url": u]] }; reply(st.bookmarks)
        case "removeBookmark": st.bookmarks = st.bookmarks.filter { ($0["id"] as? Int) != id }; reply(st.bookmarks)
        case "updateBookmark": if let u = a["url"] as? String, u.hasPrefix("http") { st.bookmarks = st.bookmarks.map { var b = $0; if (b["id"] as? Int) == id { b["title"] = a["title"] as? String ?? ""; b["url"] = u }; return b } }; reply(st.bookmarks)
        case "getDownloads": reply(st.downloads)
        case "clearDownloads": st.downloads = []; reply(true)
        case "getStats": reply(st.stats)
        case "resetStats": st.stats = ["ads": 0, "trackers": 0, "youtube": 0, "popups": 0]; reply(st.stats)
        case "updateFilters": Blocker.shared.update { e in self.rulesKey = [:]; reply(e == nil ? ["ok": true, "filters": ["generated": Blocker.shared.generated, "rules": Blocker.shared.ruleCount]] : ["ok": false, "error": e!.localizedDescription]) }
        case "getAllowlist": reply(st.allowlist)
        case "setAllowed":
            let h = (a["host"] as? String ?? "").lowercased(); var l = st.allowlist.filter { $0 != h }; if a["allowed"] as? Bool == true { l.append(h) }; st.allowlist = l; rulesKey = [:]; reply(l)
        case "clearData":
            if a["history"] as? Bool == true { st.history = [] }
            var types = Set<String>()
            if a["cookies"] as? Bool == true { types.formUnion(WKWebsiteDataStore.allWebsiteDataTypes()) }
            if a["cache"] as? Bool == true { types.formUnion([WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]) }
            WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { reply(true) }
        case "restartSetup": var s = st.settings; s["setupDone"] = false; st.settings = s; showSetup(); reply(true)
        case "openUrl": if let u = urlFromInput(a["url"] as? String ?? ""), let w = w, let t = tab(for: w) { load(u, in: t) }; reply(true)
        case "setBackground":
            guard let d = a["data"] as? String, d.hasPrefix("data:image/") else { reply(nil); return }
            var s = st.settings; s["customBackground"] = d; s["background"] = "custom"; st.settings = s; reply(s)
        case "proceedUnsafe":
            if let s = a["url"] as? String, let u = URL(string: s), let w = w, let t = tab(for: w) { Blocker.shared.bypass.insert(u.host ?? ""); load(u, in: t) }; reply(true)
        default: reply(nil)
        }
    }

    // MARK: Navigation
    private func applyRules(_ w: WKWebView, _ url: URL) {
        let host = (url.host ?? "").lowercased()
        let key = host + (Store.shared.isAllowlisted(host) ? "!" : "")
        guard rulesKey[ObjectIdentifier(w)] != key else { return }
        rulesKey[ObjectIdentifier(w)] = key
        let ucc = w.configuration.userContentController
        ucc.removeAllContentRuleLists(); ucc.removeAllUserScripts()
        guard url.scheme == "http" || url.scheme == "https" else { return }
        Blocker.shared.ruleLists(forHost: host).forEach { ucc.add($0) }
        let css = Blocker.shared.css(forHost: host)
        let cfg: [String: Any] = ["gpc": Store.shared.bool("doNotTrack"), "popups": Store.shared.bool("popups"), "css": css]
        ucc.addUserScript(WKUserScript(source: """
        (function(){ var C=\(jsonString(cfg)); var post=function(k){try{webkit.messageHandlers.novaStats.postMessage({k:k})}catch(e){}}; window.__novaReport=post;
        if(C.gpc){try{Object.defineProperty(Navigator.prototype,'globalPrivacyControl',{get:function(){return true},configurable:true})}catch(e){}}
        if(C.popups){var o=window.open;window.open=function(){var u=navigator.userActivation;if(u&&!u.isActive){post('popups');return null}return o.apply(this,arguments)}}
        if(C.css){var a=function(){var s=document.createElement('style');s.textContent=C.css;(document.head||document.documentElement).appendChild(s)};if(document.documentElement)a();else document.addEventListener('readystatechange',a,{once:true})} })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        if Store.shared.bool("youtube"), Blocker.shared.isYouTube(host), !Store.shared.isAllowlisted(host) {
            ucc.addUserScript(WKUserScript(source: "window.__NOVA_YT_RULES__ = \(jsonString(Blocker.shared.youtube));\n" + Resources.text("scripts/youtube.js"), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
    }
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences, decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel, preferences); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if !["http", "https", "nova", "about", "data", "blob"].contains(scheme) { UIApplication.shared.open(url); decisionHandler(.cancel, preferences); return }
        let isMain = action.targetFrame?.isMainFrame ?? true
        if scheme == "nova" && (!isMain || !(w.url?.scheme == "nova" || allowNova.contains(ObjectIdentifier(w)))) { decisionHandler(.cancel, preferences); return }
        if isMain {
            allowNova.remove(ObjectIdentifier(w))
            if scheme.hasPrefix("http") && Store.shared.bool("safeBrowsing") && Blocker.shared.isMalware((url.host ?? "").lowercased()) {
                decisionHandler(.cancel, preferences); allowNova.insert(ObjectIdentifier(w))
                w.load(URLRequest(url: URL(string: "nova://warning/?url=" + (url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))!)); return
            }
            applyRules(w, url)
        }
        decisionHandler(.allow, preferences)
    }
    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { tab(for: w)?.blocked = 0 }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        if let t = tab(for: w), !t.isPrivate { Store.shared.addHistory(url: w.url?.absoluteString ?? "", title: w.title ?? "") }
        refresh(); saveSession()
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
        newTab(url: nil, isPrivate: tab(for: w)?.isPrivate ?? false, configuration: c).webView
    }
    func webViewDidClose(_ w: WKWebView) { if let t = tab(for: w) { close(t) } }
}

/// Grille des onglets (comme Safari sur iPhone).
final class TabsViewController: UICollectionViewController {
    let b = BrowserViewController.shared
    init() {
        let l = UICollectionViewFlowLayout(); l.minimumInteritemSpacing = 14; l.minimumLineSpacing = 18; l.sectionInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        super.init(collectionViewLayout: l)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .secondarySystemBackground
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "c")
        let bar = UIToolbar(); bar.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(bar)
        bar.items = [UIBarButtonItem(title: L("ui.newPrivateTab"), style: .plain, target: self, action: #selector(newPrivate)), .flexibleSpace(),
                     UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(newTab)), .flexibleSpace(),
                     UIBarButtonItem(title: L("ui.done"), style: .done, target: self, action: #selector(done))]
        NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo: view.leadingAnchor), bar.trailingAnchor.constraint(equalTo: view.trailingAnchor), bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)])
    }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let cols: CGFloat = view.bounds.width > 700 ? 4 : 2
        (collectionViewLayout as? UICollectionViewFlowLayout)?.itemSize = CGSize(width: (view.bounds.width - 32 - 14 * (cols - 1)) / cols, height: (view.bounds.width - 32) / cols * 1.35)
    }
    @objc func newTab() { dismiss(animated: true) { self.b.newTab(url: nil) } }
    @objc func newPrivate() { dismiss(animated: true) { self.b.newTab(url: nil, isPrivate: true) } }
    @objc func done() { dismiss(animated: true) }
    override func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { b.tabs.count }
    override func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        let c = cv.dequeueReusableCell(withReuseIdentifier: "c", for: ip)
        c.contentView.subviews.forEach { $0.removeFromSuperview() }
        let t = b.tabs[ip.item]
        c.contentView.backgroundColor = .systemBackground; c.contentView.layer.cornerRadius = 16; c.contentView.clipsToBounds = true
        if t === b.current { c.contentView.layer.borderWidth = 3; c.contentView.layer.borderColor = UIColor.systemIndigo.cgColor } else { c.contentView.layer.borderWidth = 0 }
        let title = UILabel(frame: CGRect(x: 10, y: 0, width: c.bounds.width - 44, height: 34)); title.font = .boldSystemFont(ofSize: 13)
        title.text = t.webView.title?.isEmpty == false ? t.webView.title : L(t.isPrivate ? "ui.newPrivateTab" : "ui.newTab")
        let img = UIImageView(frame: CGRect(x: 0, y: 34, width: c.bounds.width, height: c.bounds.height - 34)); img.contentMode = .scaleAspectFill; img.clipsToBounds = true; img.image = t.snapshot
        let x = UIButton(type: .close); x.frame = CGRect(x: c.bounds.width - 34, y: 4, width: 28, height: 28)
        x.addAction(UIAction { [weak self] _ in self?.b.close(t); self?.collectionView.reloadData() }, for: .touchUpInside)
        [title, img, x].forEach { c.contentView.addSubview($0) }
        return c
    }
    override func collectionView(_ cv: UICollectionView, didSelectItemAt ip: IndexPath) { let t = b.tabs[ip.item]; dismiss(animated: true) { self.b.show(t) } }
}

final class WeakHandler: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    weak var t: BrowserViewController?
    init(_ t: BrowserViewController) { self.t = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { t?.userContentController(c, didReceive: m) }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        if let t = t { t.userContentController(c, didReceive: m, replyHandler: replyHandler) } else { replyHandler(nil, "indisponible") }
    }
}

/// Pages internes nova:// (identique à macOS).
final class NovaSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = NovaSchemeHandler()
    static let pageMap = ["newtab": "newtab.html", "private": "newtab.html", "settings": "settings.html", "history": "library.html",
                          "bookmarks": "library.html", "downloads": "library.html", "setup": "setup.html", "warning": "warning.html"]
    func webView(_ w: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let file = (url.path.isEmpty || url.path == "/") ? NovaSchemeHandler.pageMap[url.host ?? ""] : (url.path as NSString).lastPathComponent
        guard let name = file, !name.contains(".."), let data = Resources.data("pages/" + name) else { task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist)); return }
        let mime = ["html": "text/html", "js": "text/javascript", "css": "text/css", "svg": "image/svg+xml"][(name as NSString).pathExtension] ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime + "; charset=utf-8"])!)
        task.didReceive(data); task.didFinish()
    }
    func webView(_ w: WKWebView, stop task: WKURLSchemeTask) {}
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
