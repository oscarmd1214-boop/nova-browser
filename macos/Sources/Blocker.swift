import Foundation
import WebKit

/// Portage Swift de shared/tools/build-filters.mjs (mêmes règles) pour les mises à jour sur le Mac.
enum FilterCompiler {
    static let allowedOpts: Set<String> = ["third-party", "3p", "script", "image", "stylesheet", "subdocument", "xmlhttprequest", "media",
                                           "object", "other", "ping", "font", "popup", "websocket", "all", "important"]
    static let badSelector = try! NSRegularExpression(pattern: ":-abp-|:has-text|:xpath|:matches-|:upward|:remove|:style|:min-text|:watch-attr|:contains|\\+js|:matches-css|:others")
    static let hostRe = try! NSRegularExpression(pattern: "^[a-z0-9][a-z0-9.-]*\\.[a-z0-9-]{2,}$")
    static func isHost(_ h: String) -> Bool { hostRe.firstMatch(in: h, range: NSRange(h.startIndex..., in: h)) != nil }

    final class Acc {
        var sets: [String: Set<String>] = ["ads": [], "ads3p": [], "trackers": [], "trackers3p": [], "allow": [], "malware": [], "cssGeneric": []]
        var cssSites: [String: Set<String>] = [:]
    }

    static func parseAbp(_ text: String, cat: String, _ acc: Acc) {
        text.enumerateLines { raw, _ in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { return }
            if line.contains("#@#") || line.contains("#?#") || line.contains("#$#") || line.contains("#%#") { return }
            if let r = line.range(of: "##") {
                let doms = String(line[..<r.lowerBound]), sel = String(line[r.upperBound...])
                if sel.isEmpty || sel.hasPrefix("+") || badSelector.firstMatch(in: sel, range: NSRange(sel.startIndex..., in: sel)) != nil { return }
                if doms.isEmpty { acc.sets["cssGeneric"]!.insert(sel); return }
                for d in doms.split(separator: ",").map(String.init) where !d.isEmpty && !d.hasPrefix("~") && !d.contains("*") && !d.contains("/") {
                    acc.cssSites[d, default: []].insert(sel)
                }
                return
            }
            var exception = false
            if line.hasPrefix("@@") { exception = true; line.removeFirst(2) }
            guard line.hasPrefix("||") else { return }
            let body = line.dropFirst(2)
            let parts = body.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
            let pattern = String(parts[0])
            let opts = parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : []
            guard pattern.hasSuffix("^") else { return }
            let host = String(pattern.dropLast()).lowercased()
            guard isHost(host) else { return }
            var third = false
            for o in opts {
                if o == "third-party" || o == "3p" { third = true } else if !allowedOpts.contains(o) { return }
            }
            if exception { acc.sets["allow"]!.insert(host); return }
            acc.sets[third ? cat + "3p" : cat]!.insert(host)
        }
    }
    static func parseHosts(_ text: String, _ acc: Acc) {
        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { return }
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            let h = String(p.count > 1 ? p[1] : p[0]).lowercased()
            if isHost(h) { acc.sets["malware"]!.insert(h) }
        }
    }
    static func output(_ acc: Acc) -> [String: Any] {
        for c in ["ads", "trackers"] { acc.sets[c + "3p"]!.subtract(acc.sets[c]!) }
        var out: [String: Any] = ["format": 1, "generated": ISO8601DateFormatter().string(from: Date()),
                                  "sources": ["EasyList", "EasyPrivacy", "Liste FR", "Peter Lowe's list", "URLhaus (malware-filter)", "Phishing (malware-filter)"]]
        for (k, v) in acc.sets { out[k] = v.sorted() }
        out["cssSites"] = acc.cssSites.mapValues { Array($0) }
        return out
    }
}

/// Bloqueur NOVA pour macOS : listes de règles WebKit (WKContentRuleList, le mécanisme natif de Safari),
/// feuilles de style de masquage, règles YouTube et liste de sites dangereux.
final class Blocker {
    static let shared = Blocker()
    private(set) var sets: [String: Set<String>] = [:]
    private(set) var cssSites: [String: [String]] = [:]
    private(set) var genericCSS = ""
    private(set) var youtube: [String: Any] = [:]
    private(set) var ytHosts = Set<String>(), ytDomains = Set<String>()
    private(set) var ytPatterns: [String] = []
    private(set) var generated = ""
    private(set) var ruleCount = 0
    private(set) var lists: [String: WKContentRuleList] = [:]
    var bypass = Set<String>()
    let store = WKContentRuleListStore.default()!
    var ready = false
    private var readyCallbacks: [() -> Void] = []

    var userFilters: URL { Store.shared.dir.appendingPathComponent("filters") }

    func load() {
        let userFile = userFilters.appendingPathComponent("nova-filters.json")
        var json = (try? Data(contentsOf: userFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        if json == nil { json = Resources.json("filters/nova-filters.json") as? [String: Any] }
        let f = json ?? [:]
        var s: [String: Set<String>] = [:]
        for k in ["ads", "ads3p", "trackers", "trackers3p", "allow", "malware"] { s[k] = Set(f[k] as? [String] ?? []) }
        sets = s
        let generic = f["cssGeneric"] as? [String] ?? []
        genericCSS = generic.map { $0 + "{display:none!important}" }.joined(separator: "\n")
        cssSites = f["cssSites"] as? [String: [String]] ?? [:]
        generated = f["generated"] as? String ?? ""
        ruleCount = s.values.reduce(0) { $0 + $1.count } + generic.count + cssSites.values.reduce(0) { $0 + $1.count }
        var yt = Resources.json("filters/youtube.json") as? [String: Any] ?? [:]
        if let u = (try? Data(contentsOf: userFilters.appendingPathComponent("youtube.json"))).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
           (u["format"] as? Int) == 1 { yt = u }
        youtube = yt
        ytHosts = Set(yt["hosts"] as? [String] ?? [])
        ytDomains = Set(yt["blockDomains"] as? [String] ?? [])
        ytPatterns = yt["blockUrlContains"] as? [String] ?? []
    }

    static func hostIn(_ set: Set<String>?, _ host: String) -> Bool {
        guard let set = set, !host.isEmpty else { return false }
        var h = Substring(host.lowercased())
        while true {
            if set.contains(String(h)) { return true }
            guard let i = h.firstIndex(of: ".") else { return false }
            h = h[h.index(after: i)...]
        }
    }
    func isYouTube(_ host: String) -> Bool { Blocker.hostIn(ytHosts, host) }
    func isMalware(_ host: String) -> Bool { Blocker.hostIn(sets["malware"], host) && !bypass.contains(host) }

    // MARK: Listes de règles WebKit
    private static func esc(_ s: String) -> String {
        var o = ""
        for c in s { if ".*+?^${}()|[]\\/".contains(c) { o.append("\\") }; o.append(c) }
        return o
    }
    private static let types = ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "popup"]
    private static func hostRule(_ h: String, thirdParty: Bool) -> [String: Any] {
        var t: [String: Any] = ["url-filter": "^[^:]+://+([^:/]+\\.)?" + esc(h) + "[:/]", "resource-type": types]
        if thirdParty { t["load-type"] = ["third-party"] }
        return ["trigger": t, "action": ["type": "block"]]
    }
    private static func frameRule(_ h: String) -> [String: Any] {
        ["trigger": ["url-filter": "^[^:]+://+([^:/]+\\.)?" + esc(h) + "[:/]", "resource-type": ["document"], "load-context": ["child-frame"], "load-type": ["third-party"]],
         "action": ["type": "block"]]
    }
    private func allowRules() -> [[String: Any]] {
        (sets["allow"] ?? []).map { ["trigger": ["url-filter": "^[^:]+://+([^:/]+\\.)?" + Blocker.esc($0) + "[:/]"], "action": ["type": "ignore-previous-rules"]] }
    }
    private func encode(_ rules: [[String: Any]]) -> String { jsonString(rules) }

    private func definitions(frames: Bool) -> [String: String] {
        var ads = [[String: Any]](), trk = [[String: Any]]()
        for h in sets["ads"] ?? [] { ads.append(Blocker.hostRule(h, thirdParty: false)); if frames { ads.append(Blocker.frameRule(h)) } }
        for h in sets["ads3p"] ?? [] { ads.append(Blocker.hostRule(h, thirdParty: true)) }
        ads += allowRules()
        for h in (sets["trackers"] ?? []).union(sets["trackers3p"] ?? []) { trk.append(Blocker.hostRule(h, thirdParty: true)) }
        trk += allowRules()
        var yt = [[String: Any]]()
        let ifDomain = ytHosts.map { "*" + $0 }
        for d in ytDomains { yt.append(["trigger": ["url-filter": "^[^:]+://+([^:/]+\\.)?" + Blocker.esc(d) + "[:/]", "if-domain": ifDomain], "action": ["type": "block"]]) }
        for p in ytPatterns {
            let re = p.split(separator: "*", omittingEmptySubsequences: false).map { Blocker.esc(String($0)) }.joined(separator: ".*")
            yt.append(["trigger": ["url-filter": re, "if-domain": ifDomain], "action": ["type": "block"]])
        }
        let cookies3p = [["trigger": ["url-filter": ".*", "load-type": ["third-party"]], "action": ["type": "block-cookies"]]]
        let cookiesAll = [["trigger": ["url-filter": ".*"], "action": ["type": "block-cookies"]]]
        let v = generated.filter { $0.isNumber }
        return ["nova-ads-\(v)": encode(ads), "nova-trackers-\(v)": encode(trk), "nova-youtube-\(youtube["version"] as? String ?? "1")": encode(yt),
                "nova-cookies-3p": encode(cookies3p), "nova-cookies-all": encode(cookiesAll)]
    }

    /// Compile (ou relit depuis le cache WebKit) toutes les listes, puis appelle `done`.
    func prepare(force: Bool = false, done: (() -> Void)? = nil) {
        if let d = done { readyCallbacks.append(d) }
        if ready && !force { flushReady(); return }
        ready = false
        compile(frames: true)
    }
    private func compile(frames: Bool) {
        let defs = definitions(frames: frames)
        let group = DispatchGroup()
        var result: [String: WKContentRuleList] = [:]
        var failed = false
        for (id, json) in defs {
            group.enter()
            store.lookUpContentRuleList(forIdentifier: id) { list, _ in
                if let list = list { result[id] = list; group.leave(); return }
                self.store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, err in
                    if let list = list { result[id] = list } else { NSLog("NOVA: compilation %@ impossible : %@", id, String(describing: err)); failed = true }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            if failed && frames {
                // macOS plus ancien sans « load-context » : on recompile sans les règles de cadres.
                self.compile(frames: false); return
            }
            self.lists = [:]
            for (id, l) in result {
                if id.hasPrefix("nova-ads") { self.lists["ads"] = l } else if id.hasPrefix("nova-trackers") { self.lists["trackers"] = l }
                else if id.hasPrefix("nova-youtube") { self.lists["youtube"] = l } else if id == "nova-cookies-3p" { self.lists["cookies3p"] = l }
                else if id == "nova-cookies-all" { self.lists["cookiesAll"] = l }
            }
            self.ready = true
            self.cleanupOld(keep: Set(defs.keys))
            self.flushReady()
        }
    }
    private func flushReady() { let cbs = readyCallbacks; readyCallbacks = []; cbs.forEach { $0() } }
    private func cleanupOld(keep: Set<String>) {
        store.getAvailableContentRuleListIdentifiers { ids in
            for id in ids ?? [] where id.hasPrefix("nova-") && !keep.contains(id) { self.store.removeContentRuleList(forIdentifier: id) { _ in } }
        }
    }

    /// Listes à appliquer pour une page donnée.
    func ruleLists(forHost host: String) -> [WKContentRuleList] {
        let st = Store.shared
        var out = [WKContentRuleList]()
        let cookies = st.string("cookies")
        if cookies == "block-all", let l = lists["cookiesAll"] { out.append(l) }
        else if cookies == "block-third-party", let l = lists["cookies3p"] { out.append(l) }
        if st.isAllowlisted(host) { return out }
        if st.bool("adblock"), let l = lists["ads"] { out.append(l) }
        if st.bool("trackers"), let l = lists["trackers"] { out.append(l) }
        if st.bool("youtube"), isYouTube(host), let l = lists["youtube"] { out.append(l) }
        return out
    }

    /// Feuille de style de masquage pour une page.
    func css(forHost host: String) -> String {
        let st = Store.shared
        guard st.bool("adblock"), !st.isAllowlisted(host) else { return "" }
        var css = genericCSS
        var h = Substring(host)
        while true {
            if let sels = cssSites[String(h)] { css += "\n" + sels.map { $0 + "{display:none!important}" }.joined(separator: "\n") }
            guard let i = h.firstIndex(of: ".") else { break }
            h = h[h.index(after: i)...]
        }
        return css
    }

    /// Classe une ressource en échec pour les statistiques.
    func classify(url: String, pageHost: String) -> String? {
        let host = hostOf(url)
        if host.isEmpty { return nil }
        if isYouTube(pageHost) && (Blocker.hostIn(ytDomains, host) || ytPatterns.contains(where: { glob(url, $0) })) { return "youtube" }
        if Blocker.hostIn(sets["trackers"], host) || Blocker.hostIn(sets["trackers3p"], host) { return Store.shared.bool("trackers") ? "trackers" : nil }
        if Blocker.hostIn(sets["ads"], host) || Blocker.hostIn(sets["ads3p"], host) { return Store.shared.bool("adblock") ? (isYouTube(pageHost) ? "youtube" : "ads") : nil }
        return nil
    }
    private func glob(_ s: String, _ p: String) -> Bool {
        var pos = s.startIndex
        for part in p.split(separator: "*") {
            guard let r = s.range(of: part, range: pos..<s.endIndex) else { return false }
            pos = r.upperBound
        }
        return true
    }

    // MARK: Mise à jour des listes
    static let sources: [(String, String)] = [
        ("https://easylist.to/easylist/easylist.txt", "ads"), ("https://easylist-downloads.adblockplus.org/liste_fr.txt", "ads"),
        ("https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext", "ads"),
        ("https://easylist.to/easylist/easyprivacy.txt", "trackers"),
        ("https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-hosts.txt", "hosts"),
        ("https://malware-filter.gitlab.io/malware-filter/phishing-filter-hosts.txt", "hosts")
    ]
    func update(completion: @escaping (Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let acc = FilterCompiler.Acc()
            var texts: [(String, String)] = []
            let sem = DispatchSemaphore(value: 0)
            var firstError: Error?
            for (u, cat) in Blocker.sources {
                var req = URLRequest(url: URL(string: u)!); req.timeoutInterval = 60
                URLSession.shared.dataTask(with: req) { data, resp, err in
                    if let d = data, let s = String(data: d, encoding: .utf8), ((resp as? HTTPURLResponse)?.statusCode ?? 0) == 200 { texts.append((s, cat)) }
                    else if firstError == nil { firstError = err ?? NSError(domain: "NOVA", code: 1, userInfo: [NSLocalizedDescriptionKey: u]) }
                    sem.signal()
                }.resume()
                sem.wait()
            }
            if texts.filter({ $0.1 == "ads" }).isEmpty { DispatchQueue.main.async { completion(firstError) }; return }
            for (t, cat) in texts { if cat == "hosts" { FilterCompiler.parseHosts(t, acc) } else { FilterCompiler.parseAbp(t, cat: cat, acc) } }
            let out = FilterCompiler.output(acc)
            try? FileManager.default.createDirectory(at: self.userFilters, withIntermediateDirectories: true)
            if let d = try? JSONSerialization.data(withJSONObject: out) { try? d.write(to: self.userFilters.appendingPathComponent("nova-filters.json"), options: .atomic) }
            DispatchQueue.main.async {
                self.load()
                self.prepare(force: true) { completion(nil) }
            }
        }
    }
}
