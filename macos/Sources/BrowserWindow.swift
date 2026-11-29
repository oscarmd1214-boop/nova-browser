import AppKit
import WebKit

extension NSToolbarItem.Identifier {
    static let nav = NSToolbarItem.Identifier("nova.nav")
    static let reload = NSToolbarItem.Identifier("nova.reload")
    static let shield = NSToolbarItem.Identifier("nova.shield")
    static let address = NSToolbarItem.Identifier("nova.address")
    static let downloads = NSToolbarItem.Identifier("nova.downloads")
    static let tabs = NSToolbarItem.Identifier("nova.tabs")
    static let newTab = NSToolbarItem.Identifier("nova.newtab")
    static let menu = NSToolbarItem.Identifier("nova.menu")
}

func symbol(_ name: String, _ desc: String = "") -> NSImage {
    NSImage(systemSymbolName: name, accessibilityDescription: desc) ?? NSImage()
}

/// Champ d'adresse façon Safari : affiche le domaine au repos, l'URL complète en saisie.
final class AddressField: NSTextField {
    var fullURL = ""
    var onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }
}

/// Une fenêtre = un onglet (onglets natifs de macOS, comme Safari).
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, WKNavigationDelegate, WKUIDelegate,
                                     NSTextFieldDelegate, WKScriptMessageHandler, NSSearchFieldDelegate {
    let webView: WKWebView
    let isPrivate: Bool
    var pendingURL: URL?
    var pendingTitle = ""
    var blocked = 0, ytBlocked = 0
    private var editing = false
    private var allowNovaOnce = false
    private var observers: [NSKeyValueObservation] = []
    private let bridge: BridgeHandler
    private var currentRulesHost: String?

    private let addressField = AddressField()
    private let backButton = NSButton(), forwardButton = NSButton(), reloadButton = NSButton()
    private let shieldButton = NSButton(), downloadsButton = NSButton()
    private let progressBar = NSView()
    private var progressWidth: NSLayoutConstraint!
    private let findBar = NSView()
    private let findField = NSSearchField()
    private let findStatus = NSTextField(labelWithString: "")
    private var findHeight: NSLayoutConstraint!
    private let toast = NSTextField(labelWithString: "")
    private lazy var suggestions = SuggestionPanel(owner: self)

    init(configuration: WKWebViewConfiguration? = nil, url: URL?, isPrivate: Bool, lazyTitle: String? = nil) {
        self.isPrivate = isPrivate
        bridge = BridgeHandler(tab: nil)
        let cfg = configuration ?? BrowserWindowController.makeConfiguration(isPrivate: isPrivate)
        // Chaque onglet a son propre contrôleur de contenu (règles et scripts selon le site affiché).
        cfg.userContentController = WKUserContentController()
        webView = WKWebView(frame: .zero, configuration: cfg)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        bridge.tab = self
        let ucc = cfg.userContentController
        ucc.addScriptMessageHandler(WeakMessageHandler(bridge), contentWorld: .page, name: "nova")
        ucc.add(WeakMessageHandler(self), contentWorld: .page, name: "novaStats")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.customUserAgent = nil
        if #available(macOS 13.3, *) { webView.isInspectable = true }
        setupWindow(window)
        observe()
        if let u = url {
            if let t = lazyTitle { pendingURL = u; pendingTitle = t; window.title = t.isEmpty ? (u.host ?? "NOVA") : t }
            else { load(u) }
        }
        refreshToolbar()
    }
    required init?(coder: NSCoder) { fatalError() }

    static func makeConfiguration(isPrivate: Bool) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = isPrivate ? AppController.shared.privateDataStore() : .default()
        c.setURLSchemeHandler(NovaSchemeHandler.shared, forURLScheme: "nova")
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.preferences.isFraudulentWebsiteWarningEnabled = Store.shared.bool("safeBrowsing")
        c.preferences.setValue(true, forKey: "fullScreenEnabled")
        c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        c.allowsAirPlayForMediaPlayback = true
        return c
    }

    // MARK: Fenêtre et barre d'outils
    private func setupWindow(_ w: NSWindow) {
        w.delegate = self
        w.tabbingMode = .preferred
        w.tabbingIdentifier = isPrivate ? "nova-private" : "nova"
        w.titleVisibility = .hidden
        w.toolbarStyle = .unified
        w.minSize = NSSize(width: 560, height: 400)
        w.title = isPrivate ? L("ui.newPrivateTab") : L("ui.newTab")
        if isPrivate { w.appearance = NSAppearance(named: .darkAqua) }
        let tb = NSToolbar(identifier: isPrivate ? "nova-toolbar-private" : "nova-toolbar")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = false
        tb.centeredItemIdentifiers = [.address]
        w.toolbar = tb

        let content = NSView()
        content.wantsLayer = true
        w.contentView = content
        for v in [findBar, webView, progressBar, toast] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        // Barre de recherche dans la page
        findBar.wantsLayer = true
        findBar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let prev = NSButton(image: symbol("chevron.up"), target: self, action: #selector(findPrevious(_:)))
        let next = NSButton(image: symbol("chevron.down"), target: self, action: #selector(findNext(_:)))
        let done = NSButton(title: L("ui.done"), target: self, action: #selector(closeFind(_:)))
        for b in [prev, next] { b.bezelStyle = .texturedRounded }
        done.bezelStyle = .rounded
        findField.placeholderString = L("ui.findPlaceholder")
        findField.delegate = self
        findField.target = self; findField.action = #selector(findChanged(_:))
        findField.sendsSearchStringImmediately = true
        let stack = NSStackView(views: [findField, findStatus, prev, next, done])
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        findBar.addSubview(stack)
        findField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        findStatus.textColor = .secondaryLabelColor
        findBar.isHidden = true
        progressBar.wantsLayer = true
        progressBar.layer?.backgroundColor = NSColor(calibratedRed: 0.42, green: 0.36, blue: 1, alpha: 1).cgColor
        progressBar.alphaValue = 0
        toast.wantsLayer = true
        toast.layer?.cornerRadius = 10
        toast.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.85).cgColor
        toast.textColor = .windowBackgroundColor
        toast.font = .systemFont(ofSize: 13, weight: .medium)
        toast.alignment = .center
        toast.alphaValue = 0
        findHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        progressWidth = progressBar.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            findBar.topAnchor.constraint(equalTo: content.topAnchor), findBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: content.trailingAnchor), findHeight,
            stack.centerYAnchor.constraint(equalTo: findBar.centerYAnchor), stack.leadingAnchor.constraint(equalTo: findBar.leadingAnchor, constant: 12),
            webView.topAnchor.constraint(equalTo: findBar.bottomAnchor), webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor), webView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            progressBar.topAnchor.constraint(equalTo: webView.topAnchor), progressBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2.5), progressWidth,
            toast.topAnchor.constraint(equalTo: webView.topAnchor, constant: 10), toast.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            toast.heightAnchor.constraint(equalToConstant: 30), toast.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, multiplier: 0.7)
        ])
        w.setFrameAutosaveName(isPrivate ? "NOVAPrivate" : "NOVAMain")
    }

    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.nav, .reload, .flexibleSpace, .shield, .address, .flexibleSpace, .downloads, .tabs, .newTab, .menu]
    }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) + [.space] }

    private func button(_ b: NSButton, _ sym: String, _ tip: String, _ action: Selector) -> NSButton {
        b.image = symbol(sym, tip); b.bezelStyle = .texturedRounded; b.isBordered = true
        b.target = self; b.action = action; b.toolTip = tip
        b.setAccessibilityLabel(tip)
        return b
    }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case .nav:
            let s = NSStackView(views: [button(backButton, "chevron.left", L("ui.back"), #selector(goBack(_:))),
                                        button(forwardButton, "chevron.right", L("ui.forward"), #selector(goForward(_:)))])
            s.spacing = 2
            item.view = s; item.label = L("ui.back")
        case .reload:
            item.view = button(reloadButton, "arrow.clockwise", L("ui.reload"), #selector(reloadOrStop(_:))); item.label = L("ui.reload")
        case .shield:
            button(shieldButton, "shield.lefthalf.filled", L("ui.shield.title"), #selector(showShield(_:)))
            shieldButton.imagePosition = .imageLeading
            shieldButton.contentTintColor = .systemGreen
            shieldButton.font = .systemFont(ofSize: 11, weight: .bold)
            item.view = shieldButton; item.label = L("ui.shield.title")
        case .address:
            addressField.placeholderString = L("newtab.placeholder")
            addressField.delegate = self
            addressField.bezelStyle = .roundedBezel
            addressField.alignment = .center
            addressField.lineBreakMode = .byTruncatingTail
            addressField.cell?.isScrollable = true
            addressField.cell?.usesSingleLineMode = true
            addressField.font = .systemFont(ofSize: 13.5)
            addressField.target = self; addressField.action = #selector(addressEntered(_:))
            addressField.onFocus = { [weak self] in self?.beginEditing() }
            addressField.translatesAutoresizingMaskIntoConstraints = false
            let w = addressField.widthAnchor.constraint(equalToConstant: 620); w.priority = .defaultLow
            NSLayoutConstraint.activate([w, addressField.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
                                         addressField.widthAnchor.constraint(lessThanOrEqualToConstant: 900)])
            item.view = addressField; item.label = L("newtab.placeholder")
        case .downloads:
            item.view = button(downloadsButton, "arrow.down.circle", L("ui.downloads"), #selector(showDownloads(_:))); item.label = L("ui.downloads")
        case .tabs:
            item.view = button(NSButton(), "square.on.square", L("ui.tabs"), #selector(showAllTabs(_:))); item.label = L("ui.tabs")
        case .newTab:
            item.view = button(NSButton(), "plus", L("ui.newTab"), #selector(newTabAction(_:))); item.label = L("ui.newTab")
        case .menu:
            item.view = button(NSButton(), "ellipsis.circle", L("ui.menu"), #selector(showMenu(_:))); item.label = L("ui.menu")
        default: return nil
        }
        return item
    }

    // MARK: Observation et état
    private func observe() {
        observers = [
            webView.observe(\.title) { [weak self] wv, _ in self?.titleChanged() },
            webView.observe(\.url) { [weak self] _, _ in self?.refreshToolbar(); AppController.shared.saveSessionSoon() },
            webView.observe(\.canGoBack) { [weak self] _, _ in self?.refreshToolbar() },
            webView.observe(\.canGoForward) { [weak self] _, _ in self?.refreshToolbar() },
            webView.observe(\.isLoading) { [weak self] _, _ in self?.refreshToolbar() },
            webView.observe(\.estimatedProgress) { [weak self] wv, _ in self?.setProgress(wv.isLoading ? wv.estimatedProgress : 1) },
            webView.observe(\.hasOnlySecureContent) { [weak self] _, _ in self?.refreshToolbar() }
        ]
    }
    private func titleChanged() {
        let t = webView.title ?? ""
        let u = webView.url?.absoluteString ?? ""
        window?.title = t.isEmpty ? (u.hasPrefix("nova://private") ? L("ui.newPrivateTab") : u.hasPrefix("nova://newtab") ? L("ui.newTab") : shortHost(u)) : t
        if !isPrivate && !t.isEmpty { Store.shared.updateHistoryTitle(url: u, title: t) }
        AppController.shared.saveSessionSoon()
    }
    private func setProgress(_ p: Double) {
        guard let w = window?.contentView?.bounds.width else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            progressWidth.animator().constant = CGFloat(p) * w
            progressBar.animator().alphaValue = p >= 1 ? 0 : 1
        }
        if p >= 1 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in if self?.webView.isLoading == false { self?.progressWidth.constant = 0 } } }
    }
    var currentURLString: String { pendingURL?.absoluteString ?? webView.url?.absoluteString ?? "" }
    var displayURL: String {
        let u = currentURLString
        return (u.hasPrefix("nova://newtab") || u.hasPrefix("nova://private")) ? "" : u
    }
    func refreshToolbar() {
        backButton.isEnabled = webView.canGoBack
        forwardButton.isEnabled = webView.canGoForward
        reloadButton.image = symbol(webView.isLoading ? "xmark" : "arrow.clockwise")
        let u = currentURLString
        let host = shortHost(u)
        let isInternal = u.isEmpty || u.hasPrefix("nova:")
        shieldButton.isHidden = isInternal
        let allowed = Store.shared.isAllowlisted(host)
        shieldButton.contentTintColor = allowed ? .tertiaryLabelColor : .systemGreen
        shieldButton.title = blocked > 0 ? (blocked > 99 ? "99+" : "\(blocked)") : ""
        downloadsButton.contentTintColor = DownloadManager.shared.activeCount > 0 ? .controlAccentColor : nil
        downloadsButton.image = symbol(DownloadManager.shared.activeCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
        if !editing {
            addressField.fullURL = displayURL
            if displayURL.isEmpty { addressField.stringValue = "" }
            else if u.hasPrefix("nova:") { addressField.stringValue = "nova://" + (URL(string: u)?.host ?? "") }
            else { addressField.stringValue = (u.hasPrefix("https:") ? "🔒 " : "") + host }
        }
    }

    // MARK: Navigation
    func load(_ url: URL) {
        pendingURL = nil
        if url.scheme == "nova" { allowNovaOnce = true }
        var req = URLRequest(url: url)
        if Store.shared.bool("doNotTrack") && url.scheme?.hasPrefix("http") == true { req.setValue("1", forHTTPHeaderField: "DNT"); req.setValue("1", forHTTPHeaderField: "Sec-GPC") }
        webView.load(req)
    }
    func loadPendingIfNeeded() { if let u = pendingURL { load(u) } }

    @objc func addressEntered(_ sender: Any?) {
        let text = addressField.stringValue
        suggestions.close()
        let chosen = suggestions.selectedURL
        guard let url = chosen ?? urlFromInput(text) else { return }
        editing = false
        if url.scheme == "javascript" || url.scheme == "file" { return }
        load(url)
        window?.makeFirstResponder(webView)
    }
    private func beginEditing() {
        editing = true
        addressField.alignment = .left
        addressField.stringValue = displayURL
        DispatchQueue.main.async { self.addressField.currentEditor()?.selectAll(nil) }
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === addressField else { return }
        editing = false
        addressField.alignment = .center
        suggestions.close()
        refreshToolbar()
    }
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === addressField else { return }
        suggestions.update(query: addressField.stringValue, below: addressField)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if control === findField {
            if sel == #selector(NSResponder.cancelOperation(_:)) { closeFind(nil); return true }
            if sel == #selector(NSResponder.insertNewline(_:)) { findNext(nil); return true }
            return false
        }
        guard control === addressField else { return false }
        if sel == #selector(NSResponder.moveDown(_:)) { suggestions.move(1); return true }
        if sel == #selector(NSResponder.moveUp(_:)) { suggestions.move(-1); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { suggestions.close(); editing = false; refreshToolbar(); window?.makeFirstResponder(webView); return true }
        return false
    }

    @objc func goBack(_ s: Any?) { webView.goBack() }
    @objc func goForward(_ s: Any?) { webView.goForward() }
    @objc func reloadOrStop(_ s: Any?) { webView.isLoading ? webView.stopLoading() : reloadPage(s) }
    @objc func reloadPage(_ s: Any?) { if pendingURL != nil { loadPendingIfNeeded() } else { currentRulesHost = nil; webView.reload() } }
    @objc func reloadFromOrigin(_ s: Any?) { currentRulesHost = nil; webView.reloadFromOrigin() }
    @objc func focusAddress(_ s: Any?) { window?.makeFirstResponder(addressField) }
    @objc func goHome(_ s: Any?) { load(URL(string: isPrivate ? "nova://private/" : "nova://newtab/")!) }
    @objc func newTabAction(_ s: Any?) { AppController.shared.newTab(url: nil, isPrivate: isPrivate, from: self) }
    @objc override func newWindowForTab(_ sender: Any?) { newTabAction(sender) }
    @objc func showAllTabs(_ s: Any?) { window?.toggleTabOverview(s) }
    @objc func showDownloads(_ s: Any?) { AppController.shared.openInternal("downloads", from: self) }
    @objc func zoomIn(_ s: Any?) { webView.pageZoom = min(3, webView.pageZoom + 0.1) }
    @objc func zoomOut(_ s: Any?) { webView.pageZoom = max(0.5, webView.pageZoom - 0.1) }
    @objc func actualSize(_ s: Any?) { webView.pageZoom = 1 }
    @objc func printPage(_ s: Any?) {
        let op = webView.printOperation(with: NSPrintInfo.shared)
        op.view?.frame = webView.bounds
        if let w = window { op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil) }
    }
    @objc func toggleBookmark(_ s: Any?) {
        let u = webView.url?.absoluteString ?? ""
        guard u.hasPrefix("http") else { return }
        var b = Store.shared.bookmarks
        if let i = b.firstIndex(where: { ($0["url"] as? String) == u }) { b.remove(at: i) }
        else { b.append(["id": Int(Date().timeIntervalSince1970 * 1000), "title": webView.title ?? shortHost(u), "url": u]) ; showToast(L("ui.addBookmark") + " ✓") }
        Store.shared.bookmarks = b
        AppController.shared.broadcast("bookmarks", nil)
    }
    @objc func copyLink(_ s: Any?) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(webView.url?.absoluteString ?? "", forType: .string)
    }

    // MARK: Bouclier et menu
    @objc func showShield(_ sender: Any?) {
        let host = shortHost(webView.url?.absoluteString)
        guard !host.isEmpty else { return }
        let allowed = Store.shared.isAllowlisted(host)
        let m = NSMenu()
        let title = NSMenuItem(title: L("ui.shield.title"), action: nil, keyEquivalent: ""); title.isEnabled = false; m.addItem(title)
        m.addItem(withTitle: L("ui.shield.blockedHere", ["n": blocked]), action: nil, keyEquivalent: "").isEnabled = false
        if Blocker.shared.isYouTube(host) { m.addItem(withTitle: L("ui.shield.youtube", ["n": ytBlocked]), action: nil, keyEquivalent: "").isEnabled = false }
        m.addItem(.separator())
        m.addItem(withTitle: allowed ? L("ui.shield.disabledHere", ["host": host]) : L("ui.shield.enabledHere", ["host": host]), action: nil, keyEquivalent: "").isEnabled = false
        let toggle = NSMenuItem(title: allowed ? L("ui.shield.block") : L("ui.shield.allow"), action: #selector(toggleAllow(_:)), keyEquivalent: "")
        toggle.target = self; toggle.representedObject = host; m.addItem(toggle)
        m.addItem(.separator())
        let set = NSMenuItem(title: L("ui.settings"), action: #selector(AppController.showSettings(_:)), keyEquivalent: ""); set.target = AppController.shared; m.addItem(set)
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: shieldButton.bounds.height + 4), in: shieldButton)
    }
    @objc func toggleAllow(_ item: NSMenuItem) {
        guard let host = item.representedObject as? String else { return }
        AppController.shared.setAllowed(host: host, allowed: !Store.shared.isAllowlisted(host))
        reloadPage(nil)
    }
    @objc func showMenu(_ sender: NSButton) {
        let m = NSMenu()
        func add(_ t: String, _ a: Selector, _ target: AnyObject? = nil) { let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = target ?? self; m.addItem(i) }
        add(L("ui.newTab"), #selector(newTabAction(_:)))
        add(L("ui.newPrivateTab"), #selector(AppController.newPrivateWindow(_:)), AppController.shared)
        m.addItem(.separator())
        add(L("ui.bookmarks"), #selector(AppController.showBookmarks(_:)), AppController.shared)
        add(L("ui.history"), #selector(AppController.showHistory(_:)), AppController.shared)
        add(L("ui.downloads"), #selector(showDownloads(_:)))
        m.addItem(.separator())
        add(L("ui.addBookmark"), #selector(toggleBookmark(_:)))
        add(L("ui.findInPage"), #selector(showFind(_:)))
        add(L("ui.copyLink"), #selector(copyLink(_:)))
        add(L("ui.print"), #selector(printPage(_:)))
        m.addItem(.separator())
        add(L("ui.settings"), #selector(AppController.showSettings(_:)), AppController.shared)
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    // MARK: Recherche dans la page
    @objc func showFind(_ s: Any?) {
        findBar.isHidden = false
        NSAnimationContext.runAnimationGroup { _ in findHeight.animator().constant = 40 }
        window?.makeFirstResponder(findField)
    }
    @objc func closeFind(_ s: Any?) {
        findHeight.constant = 0; findBar.isHidden = true; findStatus.stringValue = ""
        webView.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges()")
        window?.makeFirstResponder(webView)
    }
    @objc func findChanged(_ s: Any?) { runFind(backwards: false) }
    @objc func findNext(_ s: Any?) { if findBar.isHidden { showFind(s) } else { runFind(backwards: false) } }
    @objc func findPrevious(_ s: Any?) { runFind(backwards: true) }
    private func runFind(backwards: Bool) {
        let q = findField.stringValue
        guard !q.isEmpty else { findStatus.stringValue = ""; return }
        let c = WKFindConfiguration(); c.backwards = backwards; c.wraps = true; c.caseSensitive = false
        webView.find(q, configuration: c) { [weak self] r in self?.findStatus.stringValue = r.matchFound ? "" : L("ui.findNone") }
    }

    func showToast(_ text: String) {
        toast.stringValue = "  " + text + "  "
        NSAnimationContext.runAnimationGroup { _ in toast.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in NSAnimationContext.runAnimationGroup { _ in self?.toast.animator().alphaValue = 0 } }
    }

    // MARK: Règles par site
    private func applyContentRules(for url: URL) {
        let host = (url.host ?? "").lowercased()
        let key = url.scheme == "nova" ? "nova:" : host + "|" + AppController.shared.rulesGeneration.description
        if key == currentRulesHost { return }
        currentRulesHost = key
        let ucc = webView.configuration.userContentController
        ucc.removeAllContentRuleLists()
        ucc.removeAllUserScripts()
        guard url.scheme == "http" || url.scheme == "https" else { return }
        for l in Blocker.shared.ruleLists(forHost: host) { ucc.add(l) }
        ucc.addUserScript(WKUserScript(source: PageScripts.common(css: Blocker.shared.css(forHost: host)), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        if Store.shared.bool("youtube"), Blocker.shared.isYouTube(host), !Store.shared.isAllowlisted(host) {
            ucc.addUserScript(WKUserScript(source: PageScripts.youtube(), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "novaStats", message.frameInfo.isMainFrame, let body = message.body as? [String: Any], let k = body["k"] as? String else { return }
        let pageHost = (webView.url?.host ?? "").lowercased()
        var counts: [String: Int] = [:]
        switch k {
        case "urls":
            if nativeCounted { return }  // comptage exact déjà fourni par WebKit
            for u in (body["urls"] as? [String] ?? []).prefix(300) { if let kind = Blocker.shared.classify(url: u, pageHost: pageHost) { counts[kind, default: 0] += 1 } }
        case "youtube": counts["youtube"] = 1
        case "popups": counts["popups"] = 1; showToast(L("ui.popupBlocked"))
        default: return
        }
        guard !counts.isEmpty else { return }
        count(counts)
    }

    /// Rappel WebKit (API non publique, stable depuis macOS 10.15) appelé quand une liste de règles agit
    /// sur une requête : permet de compter exactement les éléments bloqués.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func _webView(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String, performedAction action: NSObject, forURL url: URL) {
        let blockedLoad = (action.responds(to: NSSelectorFromString("blockedLoad")) ? (action.value(forKey: "blockedLoad") as? Bool) : true) ?? true
        guard blockedLoad, identifier.hasPrefix("nova-"), !identifier.hasPrefix("nova-cookies") else { return }
        let pageHost = (webView.url?.host ?? "").lowercased()
        let kind: String = identifier.hasPrefix("nova-youtube") ? "youtube" : identifier.hasPrefix("nova-trackers") ? "trackers" : (Blocker.shared.isYouTube(pageHost) ? "youtube" : "ads")
        nativeCounted = true
        count([kind: 1])
    }
    private var nativeCounted = false
    private func count(_ counts: [String: Int]) {
        for (kind, n) in counts {
            blocked += n
            if kind == "youtube" { ytBlocked += n }
            if !isPrivate { Store.shared.count(kind, n) }
        }
        refreshToolbar()
        AppController.shared.statsChanged()
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel, preferences); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if action.shouldPerformDownload { decisionHandler(.download, preferences); return }
        if !["http", "https", "nova", "about", "data", "blob"].contains(scheme) {
            if action.targetFrame?.isMainFrame != false { NSWorkspace.shared.open(url) }
            decisionHandler(.cancel, preferences); return
        }
        let isMain = action.targetFrame?.isMainFrame ?? true
        if scheme == "nova" {
            let fromNova = webView.url?.scheme == "nova"
            if !isMain || !(fromNova || allowNovaOnce) { decisionHandler(.cancel, preferences); return }
        }
        if isMain {
            allowNovaOnce = false
            if (action.modifierFlags.contains(.command) || action.buttonNumber == 2) && action.navigationType == .linkActivated {
                AppController.shared.newTab(url: url, isPrivate: isPrivate, from: self, background: !action.modifierFlags.contains(.shift))
                decisionHandler(.cancel, preferences); return
            }
            let host = (url.host ?? "").lowercased()
            if (scheme == "http" || scheme == "https") && Store.shared.bool("safeBrowsing") && Blocker.shared.isMalware(host) {
                decisionHandler(.cancel, preferences)
                allowNovaOnce = true
                webView.load(URLRequest(url: URL(string: "nova://warning/?url=" + (url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))!))
                return
            }
            applyContentRules(for: url)
        }
        decisionHandler(.allow, preferences)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let http = response.response as? HTTPURLResponse,
           let cd = http.value(forHTTPHeaderField: "Content-Disposition"), cd.lowercased().hasPrefix("attachment") { decisionHandler(.download); return }
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { DownloadManager.shared.track(download, isPrivate: isPrivate) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { DownloadManager.shared.track(download, isPrivate: isPrivate) }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        blocked = 0; ytBlocked = 0; refreshToolbar()
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { refreshToolbar() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let u = webView.url?.absoluteString ?? ""
        if !isPrivate { Store.shared.addHistory(url: u, title: webView.title ?? "") }
        refreshToolbar(); AppController.shared.saveSessionSoon()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        if e.code == NSURLErrorCancelled || e.code == 102 /* frame load interrupted */ { return }
        let html = "<html><head><meta name=viewport content='width=device-width'><style>body{font:16px -apple-system,sans-serif;display:grid;place-items:center;min-height:90vh;color:#888;text-align:center}h1{color:#555;font-size:22px}@media(prefers-color-scheme:dark){body{background:#1c1c1e}h1{color:#ddd}}</style></head><body><div><h1>\(L("app.name"))</h1><p>\(e.localizedDescription.replacingOccurrences(of: "<", with: "&lt;"))</p></div></body></html>"
        webView.loadHTMLString(html, baseURL: nil)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    // MARK: WKUIDelegate
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let c = AppController.shared.newTab(url: nil, isPrivate: isPrivate, from: self, configuration: configuration)
        return c.webView
    }
    func webViewDidClose(_ webView: WKWebView) { window?.performClose(nil) }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = frame.securityOrigin.host; a.informativeText = message; a.addButton(withTitle: "OK")
        if let w = window { a.beginSheetModal(for: w) { _ in completionHandler() } } else { completionHandler() }
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = frame.securityOrigin.host; a.informativeText = message; a.addButton(withTitle: "OK"); a.addButton(withTitle: L("common.cancel"))
        if let w = window { a.beginSheetModal(for: w) { completionHandler($0 == .alertFirstButtonReturn) } } else { completionHandler(false) }
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert(); a.messageText = frame.securityOrigin.host; a.informativeText = prompt
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); f.stringValue = defaultText ?? ""; a.accessoryView = f
        a.addButton(withTitle: "OK"); a.addButton(withTitle: L("common.cancel"))
        if let w = window { a.beginSheetModal(for: w) { completionHandler($0 == .alertFirstButtonReturn ? f.stringValue : nil) } } else { completionHandler(nil) }
    }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let p = NSOpenPanel(); p.allowsMultipleSelection = parameters.allowsMultipleSelection; p.canChooseDirectories = parameters.allowsDirectories
        if let w = window { p.beginSheetModal(for: w) { completionHandler($0 == .OK ? p.urls : nil) } } else { completionHandler(nil) }
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.prompt)
    }

    // MARK: NSWindowDelegate
    func windowDidBecomeKey(_ notification: Notification) {
        loadPendingIfNeeded()
        AppController.shared.lastActive = self
        refreshToolbar()
    }
    func windowWillClose(_ notification: Notification) {
        suggestions.close()
        observers.forEach { $0.invalidate() }; observers = []
        webView.stopLoading()
        let ucc = webView.configuration.userContentController
        ucc.removeAllScriptMessageHandlers()
        AppController.shared.tabClosed(self)
    }
}

/// Liste de suggestions sous la barre d'adresse (historique, favoris, recherche).
final class SuggestionPanel: NSObject {
    weak var owner: BrowserWindowController?
    private var panel: NSPanel?
    private var stack = NSStackView()
    private var items: [(title: String, sub: String, url: URL)] = []
    private var index = -1
    init(owner: BrowserWindowController) { self.owner = owner }

    var selectedURL: URL? { (panel?.isVisible == true && index > 0 && index < items.count) ? items[index].url : nil }

    func update(query: String, below field: NSView) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let win = field.window else { close(); return }
        let ql = q.lowercased()
        var out: [(String, String, URL)] = []
        let engine = Store.shared.string("searchEngine")
        let names = ["google": "Google", "bing": "Bing", "duckduckgo": "DuckDuckGo", "ecosia": "Ecosia"]
        var allowed = CharacterSet.urlQueryAllowed; allowed.remove(charactersIn: "&+=?#")
        if let su = URL(string: (searchEngines[engine] ?? searchEngines["google"]!) + (q.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")) {
            out.append(("🔍  " + q, "— " + (names[engine] ?? "Google"), su))
        }
        var seen = Set<String>()
        for e in Store.shared.bookmarks + Store.shared.history {
            guard out.count < 8, let u = e["url"] as? String, !seen.contains(u), let url = URL(string: u) else { continue }
            let t = e["title"] as? String ?? ""
            if (t + " " + u).lowercased().contains(ql) { seen.insert(u); out.append((t.isEmpty ? u : t, shortHost(u), url)) }
        }
        items = out.map { (title: $0.0, sub: $0.1, url: $0.2) }
        index = 0
        let rowH: CGFloat = 30
        let width = max(field.frame.width, 420)
        let height = CGFloat(items.count) * rowH + 12
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.hasShadow = true; p.isOpaque = false; p.backgroundColor = .clear; p.level = .popUpMenu
            let fx = NSVisualEffectView(); fx.material = .menu; fx.state = .active; fx.wantsLayer = true; fx.layer?.cornerRadius = 12; fx.layer?.masksToBounds = true
            stack.orientation = .vertical; stack.spacing = 0; stack.alignment = .leading
            stack.translatesAutoresizingMaskIntoConstraints = false
            fx.addSubview(stack)
            NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: fx.topAnchor, constant: 6), stack.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 6),
                                         stack.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -6)])
            p.contentView = fx
            panel = p
        }
        render()
        let r = field.convert(field.bounds, to: nil)
        let screenR = win.convertToScreen(r)
        panel!.setFrame(NSRect(x: screenR.midX - width / 2, y: screenR.minY - height - 6, width: width, height: height), display: true)
        if panel!.parent == nil { win.addChildWindow(panel!, ordered: .above) }
        panel!.orderFront(nil)
    }
    private func render() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, it) in items.enumerated() {
            let b = SuggestionRow(title: it.title, sub: it.sub, selected: i == index)
            b.onClick = { [weak self] in self?.choose(i) }
            stack.addArrangedSubview(b)
            b.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }
    func move(_ d: Int) { guard !items.isEmpty, panel?.isVisible == true else { return }; index = (index + d + items.count) % items.count; render() }
    private func choose(_ i: Int) {
        guard let o = owner, i < items.count else { return }
        let u = items[i].url
        close()
        o.load(u)
        o.window?.makeFirstResponder(o.webView)
    }
    func close() {
        if let p = panel { p.parent?.removeChildWindow(p); p.orderOut(nil) }
        index = -1
    }
}

final class SuggestionRow: NSView {
    var onClick: (() -> Void)?
    init(title: String, sub: String, selected: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        if selected { layer?.backgroundColor = NSColor.controlAccentColor.cgColor }
        let t = NSTextField(labelWithString: title); t.lineBreakMode = .byTruncatingTail; t.font = .systemFont(ofSize: 13)
        let s = NSTextField(labelWithString: sub); s.lineBreakMode = .byTruncatingTail; s.font = .systemFont(ofSize: 11.5)
        t.textColor = selected ? .white : .labelColor; s.textColor = selected ? NSColor.white.withAlphaComponent(0.8) : .secondaryLabelColor
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); s.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        let st = NSStackView(views: [t, s]); st.spacing = 8; st.translatesAutoresizingMaskIntoConstraints = false
        addSubview(st)
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 30), st.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                                     st.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10), st.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) { onClick?() }
}
