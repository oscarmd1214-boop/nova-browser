import Foundation

/// Ressources partagées (pages, traductions, filtres) embarquées dans l'app.
enum Resources {
    static var shared: URL = {
        if let env = ProcessInfo.processInfo.environment["NOVA_SHARED"] { return URL(fileURLWithPath: env) }
        return Bundle.main.resourceURL!.appendingPathComponent("shared")
    }()
    static func data(_ rel: String) -> Data? { try? Data(contentsOf: shared.appendingPathComponent(rel)) }
    static func text(_ rel: String) -> String { String(data: data(rel) ?? Data(), encoding: .utf8) ?? "" }
    static func json(_ rel: String) -> Any? { data(rel).flatMap { try? JSONSerialization.jsonObject(with: $0) } }
}

enum I18n {
    static var strings: [String: String] = [:]
    static var languages: [[String: String]] = (Resources.json("i18n/languages.json") as? [[String: String]]) ?? [["code": "fr", "name": "Français"]]
    static func load() {
        let lang = Store.shared.string("language").filter { $0.isLetter || $0 == "-" }
        var s = (Resources.json("i18n/fr.json") as? [String: String]) ?? [:]
        if lang != "fr", let cur = Resources.json("i18n/\(lang).json") as? [String: String] { s.merge(cur) { _, new in new } }
        strings = s
    }
}

func L(_ key: String, _ vars: [String: Any] = [:]) -> String {
    var s = I18n.strings[key] ?? key
    for (k, v) in vars { s = s.replacingOccurrences(of: "{\(k)}", with: "\(v)") }
    return s
}

func jsonString(_ v: Any?) -> String {
    guard let v = v, !(v is NSNull) else { return "null" }
    if JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) { return String(data: d, encoding: .utf8) ?? "null" }
    if let d = try? JSONSerialization.data(withJSONObject: [v]), var s = String(data: d, encoding: .utf8) { s.removeFirst(); s.removeLast(); return s }
    return "null"
}

let searchEngines: [String: String] = [
    "google": "https://www.google.com/search?q=", "bing": "https://www.bing.com/search?q=",
    "duckduckgo": "https://duckduckgo.com/?q=", "ecosia": "https://www.ecosia.org/search?q="
]

/// Transforme la saisie de la barre d'adresse en URL (adresse ou recherche).
func urlFromInput(_ input: String) -> URL? {
    let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return nil }
    if s.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) != nil || s.range(of: "^(about|nova|mailto|tel):", options: [.regularExpression, .caseInsensitive]) != nil {
        return URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? s)
    }
    let looksLikeHost = !s.contains(" ") && (
        s.range(of: "^localhost(:\\d+)?(/|$)", options: [.regularExpression, .caseInsensitive]) != nil ||
        s.range(of: "^\\d{1,3}(\\.\\d{1,3}){3}(:\\d+)?(/|$)", options: .regularExpression) != nil ||
        s.range(of: "^[^\\s/]+\\.[a-zA-Z]{2,}(:\\d+)?(/.*)?$", options: .regularExpression) != nil)
    if looksLikeHost { return URL(string: "https://" + s) ?? URL(string: "https://" + (s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? s)) }
    let base = searchEngines[Store.shared.string("searchEngine")] ?? searchEngines["google"]!
    var allowed = CharacterSet.urlQueryAllowed; allowed.remove(charactersIn: "&+=?#")
    return URL(string: base + (s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""))
}

func hostOf(_ s: String?) -> String { (URL(string: s ?? "")?.host ?? "").lowercased() }
func shortHost(_ s: String?) -> String { hostOf(s).replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression) }
