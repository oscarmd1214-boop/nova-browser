import Foundation

/// Fichier JSON local avec écriture atomique différée. Aucune donnée ne quitte le Mac.
final class JSONFile {
    let url: URL
    var value: Any
    private var pending: DispatchWorkItem?

    init(dir: URL, name: String, defaultValue: Any) {
        url = dir.appendingPathComponent(name + ".json")
        if let data = try? Data(contentsOf: url), let v = try? JSONSerialization.jsonObject(with: data) {
            if var dict = v as? [String: Any], let defs = defaultValue as? [String: Any] {
                for (k, dv) in defs where dict[k] == nil { dict[k] = dv }
                value = dict
            } else { value = v }
        } else { value = defaultValue }
    }
    func save() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveNow() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
    func saveNow() {
        pending?.cancel(); pending = nil
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: []) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

final class Store {
    static let shared = Store()
    let dir: URL
    let settingsFile, bookmarksFile, historyFile, downloadsFile, statsFile, allowFile, tabsFile: JSONFile

    static let defaultSettings: [String: Any] = [
        "setupDone": false, "language": "fr", "theme": "auto", "searchEngine": "google",
        "adblock": true, "trackers": true, "popups": true, "safeBrowsing": true, "youtube": true,
        "cookies": "block-third-party", "doNotTrack": true, "clearOnExit": false,
        "showClock": true, "background": "aurora", "customBackground": "", "restoreTabs": true
    ]
    static let defaultBookmarks: [[String: Any]] = [
        ["id": 1, "title": "YouTube", "url": "https://www.youtube.com/"],
        ["id": 2, "title": "Wikipédia", "url": "https://fr.wikipedia.org/"],
        ["id": 3, "title": "Google Maps", "url": "https://maps.google.com/"],
        ["id": 4, "title": "Gmail", "url": "https://mail.google.com/"],
        ["id": 5, "title": "Le Monde", "url": "https://www.lemonde.fr/"],
        ["id": 6, "title": "Météo-France", "url": "https://meteofrance.com/"]
    ]

    private init() {
        if let env = ProcessInfo.processInfo.environment["NOVA_DATA_DIR"] {
            dir = URL(fileURLWithPath: env)
        } else {
            dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("NOVA Browser")
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        settingsFile = JSONFile(dir: dir, name: "settings", defaultValue: Store.defaultSettings)
        bookmarksFile = JSONFile(dir: dir, name: "bookmarks", defaultValue: Store.defaultBookmarks)
        historyFile = JSONFile(dir: dir, name: "history", defaultValue: [[String: Any]]())
        downloadsFile = JSONFile(dir: dir, name: "downloads", defaultValue: [[String: Any]]())
        statsFile = JSONFile(dir: dir, name: "stats", defaultValue: ["ads": 0, "trackers": 0, "youtube": 0, "popups": 0])
        allowFile = JSONFile(dir: dir, name: "allowlist", defaultValue: [String]())
        tabsFile = JSONFile(dir: dir, name: "tabs", defaultValue: ["tabs": [[String: Any]](), "active": 0])
        // Téléchargements interrompus lors du dernier arrêt
        downloads = downloads.map { var d = $0; if (d["state"] as? String) == "progress" { d["state"] = "failed" }; return d }
    }

    var settings: [String: Any] { get { settingsFile.value as? [String: Any] ?? Store.defaultSettings } set { settingsFile.value = newValue; settingsFile.save() } }
    var bookmarks: [[String: Any]] { get { bookmarksFile.value as? [[String: Any]] ?? [] } set { bookmarksFile.value = newValue; bookmarksFile.save() } }
    var history: [[String: Any]] { get { historyFile.value as? [[String: Any]] ?? [] } set { historyFile.value = newValue; historyFile.save() } }
    var downloads: [[String: Any]] { get { downloadsFile.value as? [[String: Any]] ?? [] } set { downloadsFile.value = newValue; downloadsFile.save() } }
    var stats: [String: Int] { get { statsFile.value as? [String: Int] ?? [:] } set { statsFile.value = newValue; statsFile.save() } }
    var allowlist: [String] { get { allowFile.value as? [String] ?? [] } set { allowFile.value = newValue; allowFile.save() } }
    var session: [String: Any] { get { tabsFile.value as? [String: Any] ?? [:] } set { tabsFile.value = newValue; tabsFile.saveNow() } }

    func bool(_ k: String) -> Bool { settings[k] as? Bool ?? (Store.defaultSettings[k] as? Bool ?? false) }
    func string(_ k: String) -> String { settings[k] as? String ?? (Store.defaultSettings[k] as? String ?? "") }

    func isAllowlisted(_ host: String) -> Bool {
        let h = host.lowercased().replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        return !h.isEmpty && allowlist.contains(h)
    }

    func addHistory(url: String, title: String) {
        guard url.hasPrefix("http://") || url.hasPrefix("https://") else { return }
        var h = history
        let now = Date().timeIntervalSince1970 * 1000
        if let first = h.first, (first["url"] as? String) == url, now - ((first["time"] as? Double) ?? 0) < 60000 {
            h[0]["time"] = now; history = h; return
        }
        h.insert(["id": Int(now) + Int.random(in: 0..<1000), "url": url, "title": title, "time": now], at: 0)
        if h.count > 5000 { h.removeLast(h.count - 5000) }
        history = h
    }
    func updateHistoryTitle(url: String, title: String) {
        guard !title.isEmpty else { return }
        var h = history
        if let i = h.firstIndex(where: { ($0["url"] as? String) == url }) { h[i]["title"] = title; history = h }
    }
    func recent() -> [[String: Any]] {
        var seen = Set<String>(), out = [[String: Any]]()
        for e in history {
            let host = URL(string: e["url"] as? String ?? "")?.host ?? ""
            if seen.contains(host) { continue }
            seen.insert(host); out.append(e)
            if out.count >= 8 { break }
        }
        return out
    }
    func count(_ kind: String, _ n: Int = 1) {
        var s = stats; s[kind] = (s[kind] ?? 0) + n; stats = s
    }
    func flushAll() { for f in [settingsFile, bookmarksFile, historyFile, downloadsFile, statsFile, allowFile, tabsFile] { f.saveNow() } }
}
