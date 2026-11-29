import AppKit
import WebKit

/// Téléchargements via WKDownload, enregistrés dans le dossier Téléchargements de l'utilisateur.
final class DownloadManager: NSObject, WKDownloadDelegate {
    static let shared = DownloadManager()
    private var active: [ObjectIdentifier: (id: Int, download: WKDownload, observer: NSKeyValueObservation?, isPrivate: Bool)] = [:]
    private var privateRecords: [[String: Any]] = []

    var all: [[String: Any]] { privateRecords + Store.shared.downloads }

    func track(_ d: WKDownload, isPrivate: Bool) {
        d.delegate = self
        let id = Int(Date().timeIntervalSince1970 * 1000) + Int.random(in: 0..<1000)
        active[ObjectIdentifier(d)] = (id, d, nil, isPrivate)
    }
    private func update(_ id: Int, _ f: (inout [String: Any]) -> Void) {
        if let i = privateRecords.firstIndex(where: { ($0["id"] as? Int) == id }) { f(&privateRecords[i]); return }
        var list = Store.shared.downloads
        if let i = list.firstIndex(where: { ($0["id"] as? Int) == id }) { f(&list[i]); Store.shared.downloads = list }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        guard var entry = active[ObjectIdentifier(download)] else { completionHandler(nil); return }
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let safe = suggestedFilename.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        var dest = dir.appendingPathComponent(safe.isEmpty ? "telechargement" : safe)
        let ext = dest.pathExtension, base = dest.deletingPathExtension().lastPathComponent
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")); n += 1
        }
        let rec: [String: Any] = ["id": entry.id, "name": dest.lastPathComponent, "path": dest.path, "url": response.url?.absoluteString ?? "",
                                  "state": "progress", "received": 0, "total": max(0, response.expectedContentLength), "time": Date().timeIntervalSince1970 * 1000]
        if entry.isPrivate { privateRecords.insert(rec, at: 0) } else { var l = Store.shared.downloads; l.insert(rec, at: 0); if l.count > 200 { l.removeLast() }; Store.shared.downloads = l }
        let id = entry.id
        var last = Date.distantPast
        entry.observer = download.progress.observe(\.completedUnitCount) { [weak self] p, _ in
            DispatchQueue.main.async {
                self?.update(id) { $0["received"] = Int(p.completedUnitCount); if p.totalUnitCount > 0 { $0["total"] = Int(p.totalUnitCount) } }
                if Date().timeIntervalSince(last) > 0.5 { last = Date(); AppController.shared.broadcast("downloads", nil); AppController.shared.refreshToolbars() }
            }
        }
        active[ObjectIdentifier(download)] = entry
        AppController.shared.toast(L("ui.downloadStarted", ["name": dest.lastPathComponent]))
        completionHandler(dest)
        AppController.shared.refreshToolbars()
    }
    func downloadDidFinish(_ download: WKDownload) { finish(download, state: "done") }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        finish(download, state: (error as NSError).code == NSURLErrorCancelled ? "cancelled" : "failed")
    }
    private func finish(_ d: WKDownload, state: String) {
        guard let e = active.removeValue(forKey: ObjectIdentifier(d)) else { return }
        e.observer?.invalidate()
        update(e.id) { $0["state"] = state; if state == "done" { $0["received"] = Int(d.progress.completedUnitCount) } }
        if state == "done", let r = all.first(where: { ($0["id"] as? Int) == e.id }) {
            AppController.shared.toast(L("ui.downloadFinished", ["name": r["name"] as? String ?? ""]))
            if let p = r["path"] as? String { DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: p) }
        }
        AppController.shared.broadcast("downloads", nil)
        AppController.shared.refreshToolbars()
    }
    var activeCount: Int { active.count }

    func action(id: Int, action: String) {
        guard let r = all.first(where: { ($0["id"] as? Int) == id }) else { return }
        let path = r["path"] as? String ?? ""
        switch action {
        case "open": if FileManager.default.fileExists(atPath: path) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        case "show": NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case "cancel": active.values.first(where: { $0.id == id })?.download.cancel { _ in }
        case "remove":
            privateRecords.removeAll { ($0["id"] as? Int) == id }
            Store.shared.downloads = Store.shared.downloads.filter { ($0["id"] as? Int) != id }
        default: break
        }
    }
    func clear() {
        privateRecords.removeAll { ($0["state"] as? String) != "progress" }
        Store.shared.downloads = Store.shared.downloads.filter { ($0["state"] as? String) == "progress" }
    }
    func clearPrivate() { privateRecords.removeAll() }
}
