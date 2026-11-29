package app.nova.browser

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * Bloqueur NOVA pour Android : interception des requêtes (shouldInterceptRequest) à partir des listes
 * EasyList / EasyPrivacy / Liste FR / Peter Lowe, règles YouTube et liste de sites dangereux.
 */
object Blocker {
    @Volatile var ads: Set<String> = emptySet(); @Volatile var ads3p: Set<String> = emptySet()
    @Volatile var trackers: Set<String> = emptySet(); @Volatile var trackers3p: Set<String> = emptySet()
    @Volatile var allow: Set<String> = emptySet(); @Volatile var malware: Set<String> = emptySet()
    @Volatile var genericCss = ""
    @Volatile var cssSites: JSONObject = JSONObject()
    @Volatile var youtube: JSONObject = JSONObject()
    @Volatile var ytHosts: Set<String> = emptySet(); @Volatile var ytDomains: Set<String> = emptySet()
    @Volatile var ytPatterns: List<String> = emptyList()
    @Volatile var generated = ""; @Volatile var ruleCount = 0
    @Volatile var loaded = false
    val bypass = java.util.Collections.synchronizedSet(HashSet<String>())

    private fun userFile(ctx: Context) = File(Store.dir, "filters/nova-filters.json")

    fun load(ctx: Context) {
        val uf = userFile(ctx)
        val text = if (uf.exists()) uf.readText() else ctx.assets.open("shared/filters/nova-filters.json").bufferedReader().use { it.readText() }
        apply(JSONObject(text))
        var yt = JSONObject(ctx.assets.open("shared/filters/youtube.json").bufferedReader().use { it.readText() })
        val uy = File(Store.dir, "filters/youtube.json")
        if (uy.exists()) try { val j = JSONObject(uy.readText()); if (j.optInt("format") == 1) yt = j } catch (_: Exception) {}
        youtube = yt
        ytHosts = set(yt.optJSONArray("hosts")); ytDomains = set(yt.optJSONArray("blockDomains"))
        ytPatterns = (0 until (yt.optJSONArray("blockUrlContains")?.length() ?: 0)).map { yt.getJSONArray("blockUrlContains").getString(it) }
        loaded = true
    }
    private fun set(a: JSONArray?): Set<String> { val s = HashSet<String>(a?.length() ?: 0); if (a != null) for (i in 0 until a.length()) s.add(a.getString(i)); return s }
    private fun apply(f: JSONObject) {
        ads = set(f.optJSONArray("ads")); ads3p = set(f.optJSONArray("ads3p")); trackers = set(f.optJSONArray("trackers"))
        trackers3p = set(f.optJSONArray("trackers3p")); allow = set(f.optJSONArray("allow")); malware = set(f.optJSONArray("malware"))
        val g = f.optJSONArray("cssGeneric") ?: JSONArray()
        genericCss = (0 until g.length()).joinToString("\n") { g.getString(it) + "{display:none!important}" }
        cssSites = f.optJSONObject("cssSites") ?: JSONObject()
        generated = f.optString("generated")
        ruleCount = ads.size + ads3p.size + trackers.size + trackers3p.size + allow.size + malware.size + g.length() + cssSites.length()
    }

    fun hostIn(set: Set<String>, host: String): Boolean {
        if (host.isEmpty()) return false
        var h = host
        while (true) {
            if (h in set) return true
            val i = h.indexOf('.'); if (i < 0) return false
            h = h.substring(i + 1)
        }
    }
    /** Domaine enregistrable approximatif (deux derniers labels, trois pour co.uk, com.au…). */
    fun baseDomain(host: String): String {
        val p = host.split('.')
        if (p.size <= 2) return host
        val sld = p[p.size - 2]
        return if (sld.length <= 3 && p.last().length == 2 && p.size >= 3) p.takeLast(3).joinToString(".") else p.takeLast(2).joinToString(".")
    }
    fun isYouTube(host: String) = hostIn(ytHosts, host)
    fun isMalware(host: String) = hostIn(malware, host) && host !in bypass

    private fun glob(s: String, p: String): Boolean {
        var pos = 0
        for (part in p.split('*')) { if (part.isEmpty()) continue; val i = s.indexOf(part, pos); if (i < 0) return false; pos = i + part.length }
        return true
    }

    /** Décision pour une sous-ressource : null = autorisé, sinon catégorie bloquée. */
    fun check(url: String, pageHost: String): String? {
        if (!loaded || !(url.startsWith("http") || url.startsWith("ws"))) return null
        if (Store.isAllowlisted(pageHost)) return null
        val host = hostOf(url)
        if (host.isEmpty() || hostIn(allow, host)) return null
        val onYT = isYouTube(pageHost)
        if (onYT && Store.bool("youtube") && (hostIn(ytDomains, host) || ytPatterns.any { glob(url, it) })) return "youtube"
        val third = pageHost.isEmpty() || baseDomain(host) != baseDomain(pageHost)
        if (Store.bool("trackers") && (hostIn(trackers, host) || (third && hostIn(trackers3p, host)))) return "trackers"
        if (Store.bool("adblock") && (hostIn(ads, host) || (third && hostIn(ads3p, host)))) return if (onYT) "youtube" else "ads"
        if (Store.bool("safeBrowsing") && hostIn(malware, host)) return "ads"
        return null
    }

    val empty get() = android.webkit.WebResourceResponse("text/plain", "utf-8", 403, "Blocked", mapOf("Access-Control-Allow-Origin" to "*"), ByteArrayInputStream(ByteArray(0)))

    /** Feuille de style de masquage propre à un site (le CSS générique est injecté au début du document). */
    fun siteCss(host: String): String {
        if (!Store.bool("adblock") || Store.isAllowlisted(host)) return ""
        val sb = StringBuilder()
        var h = host
        while (true) {
            cssSites.optJSONArray(h)?.let { a -> for (i in 0 until a.length()) sb.append(a.getString(i)).append("{display:none!important}\n") }
            val i = h.indexOf('.'); if (i < 0) break
            h = h.substring(i + 1)
        }
        return sb.toString()
    }

    // ---------- Mise à jour des listes (même logique que shared/tools/build-filters.mjs) ----------
    private val sources = listOf(
        "https://easylist.to/easylist/easylist.txt" to "ads", "https://easylist-downloads.adblockplus.org/liste_fr.txt" to "ads",
        "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext" to "ads",
        "https://easylist.to/easylist/easyprivacy.txt" to "trackers",
        "https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-hosts.txt" to "hosts",
        "https://malware-filter.gitlab.io/malware-filter/phishing-filter-hosts.txt" to "hosts"
    )
    private val allowedOpts = setOf("third-party", "3p", "script", "image", "stylesheet", "subdocument", "xmlhttprequest", "media", "object", "other", "ping", "font", "popup", "websocket", "all", "important")
    private val badSel = Regex(":-abp-|:has-text|:xpath|:matches-|:upward|:remove|:style|:min-text|:watch-attr|:contains|\\+js|:matches-css|:others")
    private val hostRe = Regex("^[a-z0-9][a-z0-9.-]*\\.[a-z0-9-]{2,}$")

    fun update(ctx: Context): String? {
        val acc = mutableMapOf("ads" to HashSet<String>(), "ads3p" to HashSet(), "trackers" to HashSet(), "trackers3p" to HashSet(),
            "allow" to HashSet(), "malware" to HashSet(), "cssGeneric" to HashSet())
        val sites = HashMap<String, HashSet<String>>()
        var okAds = false
        for ((u, cat) in sources) {
            val text = try {
                val c = URL(u).openConnection() as HttpURLConnection
                c.connectTimeout = 20000; c.readTimeout = 60000
                if (c.responseCode != 200) null else c.inputStream.bufferedReader().use { it.readText() }
            } catch (e: Exception) { null } ?: continue
            if (cat == "ads") okAds = true
            if (cat == "hosts") text.lineSequence().forEach { raw ->
                val l = raw.trim(); if (l.isEmpty() || l.startsWith("#")) return@forEach
                val p = l.split(Regex("\\s+")); val h = (if (p.size > 1) p[1] else p[0]).lowercase()
                if (hostRe.matches(h)) acc["malware"]!!.add(h)
            } else text.lineSequence().forEach { raw ->
                var line = raw.trim()
                if (line.isEmpty() || line.startsWith("!") || line.startsWith("[")) return@forEach
                if (line.contains("#@#") || line.contains("#?#") || line.contains("#$#") || line.contains("#%#")) return@forEach
                val hh = line.indexOf("##")
                if (hh >= 0) {
                    val doms = line.substring(0, hh); val sel = line.substring(hh + 2)
                    if (sel.isEmpty() || sel.startsWith("+") || badSel.containsMatchIn(sel)) return@forEach
                    if (doms.isEmpty()) { acc["cssGeneric"]!!.add(sel); return@forEach }
                    doms.split(',').filter { it.isNotEmpty() && !it.startsWith("~") && !it.contains('*') && !it.contains('/') }.forEach { sites.getOrPut(it) { HashSet() }.add(sel) }
                    return@forEach
                }
                var exception = false
                if (line.startsWith("@@")) { exception = true; line = line.substring(2) }
                if (!line.startsWith("||")) return@forEach
                val d = line.indexOf('$')
                val pattern = if (d >= 0) line.substring(2, d) else line.substring(2)
                val opts = if (d >= 0) line.substring(d + 1).split(',') else emptyList()
                if (!pattern.endsWith("^")) return@forEach
                val host = pattern.dropLast(1).lowercase()
                if (!hostRe.matches(host)) return@forEach
                var third = false
                for (o in opts) { if (o == "third-party" || o == "3p") third = true else if (o !in allowedOpts) return@forEach }
                if (exception) { acc["allow"]!!.add(host); return@forEach }
                acc[if (third) cat + "3p" else cat]!!.add(host)
            }
        }
        if (!okAds) return "réseau indisponible"
        for (c in listOf("ads", "trackers")) acc[c + "3p"]!!.removeAll(acc[c]!!)
        val out = JSONObject().put("format", 1).put("generated", java.time.Instant.now().toString())
        for ((k, v) in acc) out.put(k, JSONArray(v.sorted()))
        val cs = JSONObject(); for ((k, v) in sites) cs.put(k, JSONArray(v.toList())); out.put("cssSites", cs)
        val f = userFile(ctx); f.parentFile?.mkdirs(); f.writeText(out.toString())
        apply(out)
        return null
    }
}
