package app.nova.browser

import android.app.DownloadManager
import android.content.Context
import android.content.Intent
import android.webkit.CookieManager
import android.webkit.WebStorage
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebViewFeature
import org.json.JSONArray
import org.json.JSONObject
import kotlin.concurrent.thread

/** Pont NOVA : n'accepte que les pages internes (origine appassets, cadre principal). */
class Bridge(private val act: MainActivity) {
    var setupProxy: JavaScriptReplyProxy? = null

    fun onMessage(tab: Tab?, data: String, proxy: JavaScriptReplyProxy) {
        val msg = try { JSONObject(data) } catch (e: Exception) { return }
        val id = msg.optInt("id")
        val method = msg.optString("method")
        val args = msg.optJSONObject("args") ?: JSONObject()
        if (tab == null) setupProxy = proxy
        handle(method, args, tab) { result ->
            val out = JSONObject().put("id", id).put("result", result ?: JSONObject.NULL)
            try { proxy.postMessage(out.toString()) } catch (_: Exception) {}
        }
    }

    fun state(): JSONObject = JSONObject()
        .put("platform", "android").put("platformLabel", "Android ${android.os.Build.VERSION.RELEASE} (API ${android.os.Build.VERSION.SDK_INT}) · ${android.os.Build.MODEL}")
        .put("version", BuildConfigVersion.NAME).put("engine", "Android System WebView " + (android.webkit.WebView.getCurrentWebViewPackage()?.versionName ?: ""))
        .put("settings", Store.settings.obj).put("strings", I18n.strings).put("languages", I18n.languages)
        .put("stats", Store.stats.obj).put("favorites", Store.bookmarks.arr).put("recent", Store.recent())
        .put("filters", JSONObject().put("generated", Blocker.generated).put("rules", Blocker.ruleCount)).put("dataPath", Store.dir.path)

    private val settingKeys = Store.defaultSettings().keys().asSequence().toSet() - "customBackground"

    fun applySettings(a: JSONObject) {
        val changed = mutableSetOf<String>()
        a.keys().forEach { k -> if (k in settingKeys) { Store.settings.obj.put(k, a.get(k)); changed.add(k) } }
        Store.settings.save()
        if ("language" in changed) I18n.load(act)
        act.settingsChanged(changed)
        broadcast("settings", Store.settings.obj)
    }

    fun broadcast(name: String, data: Any?) {
        val msg = JSONObject().put("event", name).put("data", data ?: JSONObject.NULL).toString()
        for (t in act.tabs) if (Internal.isInternal(t.webView?.url)) try { t.bridgeProxy?.postMessage(msg) } catch (_: Exception) {}
        if (act.setupVisible) try { setupProxy?.postMessage(msg) } catch (_: Exception) {}
    }

    private fun arrFilter(a: JSONArray, keep: (JSONObject) -> Boolean): JSONArray { val o = JSONArray(); for (i in 0 until a.length()) { val e = a.getJSONObject(i); if (keep(e)) o.put(e) }; return o }

    fun handle(method: String, a: JSONObject, tab: Tab?, reply: (Any?) -> Unit) {
        when (method) {
            "getState" -> reply(state())
            "setSettings" -> { applySettings(a); reply(Store.settings.obj) }
            "completeSetup" -> { a.put("setupDone", true); applySettings(a); Store.settings.saveNow(); reply(Store.settings.obj); act.finishSetup() }
            "getHistory" -> {
                val q = a.optString("q").lowercase(); val lim = a.optInt("limit", 500)
                val out = JSONArray(); val h = Store.history.arr
                for (i in 0 until h.length()) { val e = h.getJSONObject(i); if (q.isEmpty() || (e.optString("title") + " " + e.optString("url")).lowercase().contains(q)) out.put(e); if (out.length() >= lim) break }
                reply(out)
            }
            "deleteHistory" -> { val id = a.optLong("id"); Store.history.value = arrFilter(Store.history.arr) { it.optLong("id") != id }; Store.history.save(); reply(true) }
            "clearHistory" -> { Store.history.value = JSONArray(); Store.history.saveNow(); reply(true) }
            "getBookmarks" -> reply(Store.bookmarks.arr)
            "addBookmark" -> { val u = a.optString("url"); if (u.startsWith("http")) { Store.bookmarks.arr.put(JSONObject().put("id", System.currentTimeMillis()).put("title", a.optString("title").take(200)).put("url", u)); Store.bookmarks.save(); act.refreshChrome() }; reply(Store.bookmarks.arr) }
            "removeBookmark" -> { val id = a.optLong("id"); Store.bookmarks.value = arrFilter(Store.bookmarks.arr) { it.optLong("id") != id }; Store.bookmarks.save(); act.refreshChrome(); reply(Store.bookmarks.arr) }
            "updateBookmark" -> {
                val id = a.optLong("id"); val u = a.optString("url")
                if (u.startsWith("http")) { val b = Store.bookmarks.arr; for (i in 0 until b.length()) { val e = b.getJSONObject(i); if (e.optLong("id") == id) { e.put("title", a.optString("title")); e.put("url", u) } }; Store.bookmarks.save() }
                reply(Store.bookmarks.arr)
            }
            "getDownloads" -> reply(act.downloadsList())
            "clearDownloads" -> { Store.downloads.value = arrFilter(act.downloadsList()) { it.optString("state") == "progress" }; Store.downloads.save(); reply(true) }
            "downloadAction" -> { act.downloadAction(a.optLong("id"), a.optString("action")); reply(true) }
            "getStats" -> reply(Store.stats.obj)
            "resetStats" -> { Store.stats.value = JSONObject("""{"ads":0,"trackers":0,"youtube":0,"popups":0}"""); Store.stats.save(); reply(Store.stats.obj) }
            "updateFilters" -> thread {
                val err = try { Blocker.update(act) } catch (e: Exception) { e.message ?: "erreur" }
                act.runOnUiThread {
                    act.reinstallScripts()
                    reply(if (err == null) JSONObject().put("ok", true).put("filters", JSONObject().put("generated", Blocker.generated).put("rules", Blocker.ruleCount))
                          else JSONObject().put("ok", false).put("error", err))
                }
            }
            "getAllowlist" -> reply(Store.allowlist.arr)
            "setAllowed" -> { act.setAllowed(a.optString("host"), a.optBoolean("allowed")); reply(Store.allowlist.arr) }
            "clearData" -> {
                if (a.optBoolean("history")) { Store.history.value = JSONArray(); Store.history.saveNow() }
                if (a.optBoolean("cookies")) { CookieManager.getInstance().removeAllCookies(null); WebStorage.getInstance().deleteAllData() }
                if (a.optBoolean("cache")) act.tabs.firstOrNull { it.webView != null }?.webView?.clearCache(true)
                reply(true)
            }
            "restartSetup" -> { Store.settings.obj.put("setupDone", false); Store.settings.saveNow(); act.showSetup(); reply(true) }
            "openUrl" -> { val u = urlFromInput(a.optString("url")); if (u != null) { if (a.optBoolean("newTab") || tab == null) act.newTab(u, tab?.isPrivate ?: false) else tab.load(u) }; reply(true) }
            "setBackground" -> {
                val d = a.optString("data")
                if (!d.startsWith("data:image/") || d.length > 6_000_000) reply(null) else {
                    Store.settings.obj.put("customBackground", d).put("background", "custom"); Store.settings.save(); broadcast("settings", Store.settings.obj); reply(Store.settings.obj)
                }
            }
            "proceedUnsafe" -> { val u = a.optString("url"); if (u.startsWith("http")) { Blocker.bypass.add(hostOf(u)); tab?.load(u) }; reply(true) }
            else -> reply(null)
        }
    }
}

object BuildConfigVersion { const val NAME = "1.0.0" }
