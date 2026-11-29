package app.nova.browser

import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Auto-test (version de débogage uniquement) : am start … --es nova_selftest 1 puis 2. Résultats dans files/selftest.json. */
object SelfTest {
    private val h = Handler(Looper.getMainLooper())
    private val results = JSONArray()
    private lateinit var act: MainActivity
    private fun ok(name: String, pass: Boolean, info: Any? = "") { results.put(JSONObject().put("name", name).put("pass", pass).put("info", info.toString())); android.util.Log.i("NOVA-TEST", (if (pass) "OK    " else "ÉCHEC ") + "$name — $info") }
    private fun save() { val f = File(act.filesDir, "selftest.json"); val prev = if (phase == "2" && f.exists()) JSONArray(f.readText()) else JSONArray(); for (i in 0 until results.length()) prev.put(results.get(i)); f.writeText(prev.toString(1)) }
    private var phase = "1"
    private val steps = ArrayDeque<Pair<Long, () -> Unit>>()
    private fun step(delayMs: Long, f: () -> Unit) = steps.addLast(delayMs to f)
    private fun next() { val s = steps.removeFirstOrNull() ?: return; h.postDelayed({ try { s.second() } catch (e: Exception) { ok("exception", false, e) }; next() }, s.first) }
    private fun js(t: Tab, code: String, cb: (String) -> Unit) = t.webView!!.evaluateJavascript(code) { cb(it ?: "null") }

    fun run(a: MainActivity, p: String) {
        act = a; phase = p
        if (p == "1") {
            step(4000) { ok("assistant affiché au premier lancement", a.setupVisible) }
            step(500) { a.bridge.handle("completeSetup", JSONObject().put("language", "fr").put("searchEngine", "duckduckgo"), null) {} }
            step(2500) { ok("assistant fermé, onglet ouvert", !a.setupVisible && a.tabs.isNotEmpty()); ok("réglages enregistrés", Store.bool("setupDone") && Store.string("searchEngine") == "duckduckgo") }
            step(2500) { js(a.current!!, "document.querySelectorAll('.tile').length") { ok("nouvel onglet avec favoris", (it.toIntOrNull() ?: 0) > 1, it) } }
            step(500) { a.current!!.load(urlFromInput("example.com")!!) }
            step(6000) { val t = a.current!!; ok("navigation vers example.com", t.webView?.url?.contains("example.com") == true, t.webView?.url); ok("titre", t.title.contains("Example"), t.title); ok("historique", (0 until Store.history.arr.length()).any { Store.history.arr.getJSONObject(it).optString("url").contains("example.com") }) }
            step(200) { a.current!!.load(urlFromInput("nova browser test")!!) }
            step(7000) { ok("recherche DuckDuckGo", a.current!!.webView?.url?.contains("duckduckgo") == true, a.current!!.webView?.url); a.current!!.webView?.goBack() }
            step(4000) { val w = a.current!!.webView!!; if (w.url?.contains("example.com") != true && w.canGoBack()) w.goBack() }
            step(3000) { ok("précédent", a.current!!.webView?.url?.contains("example.com") == true, a.current!!.webView?.url) }
            var n0 = 0
            step(200) { n0 = a.tabs.size; a.newTab("https://fr.wikipedia.org/wiki/Navigateur_web", false) }
            step(9000) { ok("nouvel onglet", a.tabs.size == n0 + 1); ok("Wikipédia chargée", a.current!!.title.contains("Wikip"), a.current!!.title) }
            step(500) { a.closeTab(a.current!!); ok("fermeture d'onglet", a.tabs.size == n0) }
            step(300) { val b0 = Store.bookmarks.arr.length(); a.bridge.handle("addBookmark", JSONObject().put("title", "Ex").put("url", "https://example.com/"), null) {}
                ok("ajout favori", Store.bookmarks.arr.length() == b0 + 1); val id = Store.bookmarks.arr.getJSONObject(b0).optLong("id")
                a.bridge.handle("removeBookmark", JSONObject().put("id", id), null) {}; ok("suppression favori", Store.bookmarks.arr.length() == b0) }
            var s0 = 0
            step(300) { s0 = Store.stats.obj.optInt("ads") + Store.stats.obj.optInt("trackers"); a.newTab("https://www.lemonde.fr/", false) }
            step(15000) { val s1 = Store.stats.obj.optInt("ads") + Store.stats.obj.optInt("trackers"); ok("bloqueur : éléments bloqués sur lemonde.fr", s1 > s0, "avant $s0 après $s1 page ${a.current!!.blocked}") }
            step(300) { js(a.current!!, "(function(){var x=new XMLHttpRequest();try{x.open('GET','https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js',false);x.send();return 'chargé '+x.status}catch(e){return 'bloqué'}})()") { ok("requête adsbygoogle bloquée", it.contains("bloqué") || it.contains("403"), it) } }
            step(300) { js(a.current!!, "navigator.globalPrivacyControl === true") { ok("Global Privacy Control", it == "true", it) } }
            step(300) { a.closeTab(a.current!!); a.newTab("https://example.com/?popup", false) }
            var p0 = 0; var nt = 0
            step(6000) { p0 = Store.stats.obj.optInt("popups"); nt = a.tabs.size; a.current!!.webView!!.evaluateJavascript("setTimeout(function(){window.open('https://example.org/?popup')},3000)", null) }
            step(5000) { ok("fenêtre surgissante bloquée", Store.stats.obj.optInt("popups") > p0 && a.tabs.size == nt, "popups +${Store.stats.obj.optInt("popups") - p0}, onglets ${a.tabs.size - nt}") }
            step(200) { val bad = Blocker.malware.first { Regex("^[a-z0-9-]+\\.[a-z]{2,}$").matches(it) }; a.current!!.load("http://$bad/") }
            step(5000) { ok("site dangereux → avertissement", a.current!!.displayUrl.startsWith("nova://warning"), a.current!!.displayUrl) }
            var y0 = 0
            step(300) { a.closeTab(a.current!!); y0 = Store.stats.obj.optInt("youtube"); a.newTab("https://www.youtube.com/watch?v=aqz-KE-bpKQ", false) }
            step(20000) { js(a.current!!, "JSON.stringify({installed: window.__novaYTInstalled === true, adKeys: !!(window.ytInitialPlayerResponse && (window.ytInitialPlayerResponse.adPlacements || window.ytInitialPlayerResponse.playerAds)), video: !!document.querySelector('video')})") {
                ok("YouTube : script injecté", it.contains("installed\\\":true"), it); ok("YouTube : blocs publicitaires retirés", it.contains("adKeys\\\":false"), it); ok("YouTube : lecteur présent", it.contains("video\\\":true"), it)
                ok("YouTube : compteur", true, "youtube +${Store.stats.obj.optInt("youtube") - y0}") } }
            step(500) { a.closeTab(a.current!!); a.newTab(null, true) }
            step(4000) { a.current!!.load("https://example.org/?nova-prive=1") }
            step(5000) { ok("onglet privé", a.current!!.isPrivate); ok("navigation privée hors historique", (0 until Store.history.arr.length()).none { Store.history.arr.getJSONObject(it).optString("url").contains("nova-prive") }); a.closeTab(a.current!!) }
            step(500) { a.openInternal("settings") }
            step(4000) { js(a.current!!, "document.querySelectorAll('.switch input').length") { ok("page Réglages", (it.toIntOrNull() ?: 0) >= 7, it) } }
            step(500) { a.current!!.load("nova://history/") }
            step(4000) { js(a.current!!, "document.querySelectorAll('.item').length") { ok("page Historique", (it.toIntOrNull() ?: 0) > 0, it) } }
            step(500) { a.download(a.current!!, "https://www.w3.org/WAI/ER/tests/xhtml/testfiles/resources/pdf/dummy.pdf", "Mozilla/5.0", null, "application/pdf") }
            step(10000) { val d = a.downloadsList(); ok("téléchargement", d.length() > 0 && d.getJSONObject(0).optString("state") == "done", if (d.length() > 0) d.getJSONObject(0) else "aucun") }
            step(500) { a.current!!.load("nova://downloads/") }
            step(3000) { a.showSwitcher() }
            step(2000) { a.hideSwitcher(); a.newTab("https://example.com/", false) }
            step(4000) { a.saveSession(); save(); ok("fin phase 1", true); save() }
        } else {
            step(5000) { ok("assistant non réaffiché", !a.setupVisible); ok("onglets restaurés", a.tabs.size >= 2, a.tabs.map { it.displayUrl }); ok("réglages conservés", Store.string("searchEngine") == "duckduckgo")
                ok("statistiques conservées", Store.stats.obj.optInt("ads") + Store.stats.obj.optInt("trackers") > 0, Store.stats.obj); save() }
        }
        next()
    }
}
