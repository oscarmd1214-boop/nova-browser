package app.nova.browser

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Stockage local JSON (dossier privé de l'application). Rien n'est envoyé à un serveur. */
class JsonFile(dir: File, name: String, private val default: () -> Any) {
    private val file = File(dir, "$name.json")
    private val handler = Handler(Looper.getMainLooper())
    private val saver = Runnable { saveNow() }
    var value: Any = load()

    private fun load(): Any = try {
        val t = file.readText()
        val d = default()
        if (t.trimStart().startsWith("[")) JSONArray(t) else {
            val o = JSONObject(t)
            if (d is JSONObject) d.keys().forEach { k -> if (!o.has(k)) o.put(k, d.get(k)) }
            o
        }
    } catch (e: Exception) { default() }

    fun save() { handler.removeCallbacks(saver); handler.postDelayed(saver, 400) }
    @Synchronized fun saveNow() {
        handler.removeCallbacks(saver)
        try { val tmp = File(file.path + ".tmp"); tmp.writeText(value.toString()); tmp.renameTo(file) } catch (_: Exception) {}
    }
    val obj get() = value as JSONObject
    val arr get() = value as JSONArray
}

object Store {
    lateinit var dir: File
    lateinit var settings: JsonFile
    lateinit var bookmarks: JsonFile
    lateinit var history: JsonFile
    lateinit var downloads: JsonFile
    lateinit var stats: JsonFile
    lateinit var allowlist: JsonFile
    lateinit var tabs: JsonFile
    private var ready = false

    fun defaultSettings() = JSONObject(
        """{"setupDone":false,"language":"fr","theme":"auto","searchEngine":"google","adblock":true,"trackers":true,"popups":true,
        "safeBrowsing":true,"youtube":true,"cookies":"block-third-party","doNotTrack":true,"clearOnExit":false,"showClock":true,
        "background":"aurora","customBackground":"","restoreTabs":true}"""
    )
    private fun defaultBookmarks() = JSONArray(
        """[{"id":1,"title":"YouTube","url":"https://www.youtube.com/"},{"id":2,"title":"Wikipédia","url":"https://fr.wikipedia.org/"},
        {"id":3,"title":"Google Maps","url":"https://maps.google.com/"},{"id":4,"title":"Gmail","url":"https://mail.google.com/"},
        {"id":5,"title":"Le Monde","url":"https://www.lemonde.fr/"},{"id":6,"title":"Météo-France","url":"https://meteofrance.com/"}]"""
    )

    fun init(ctx: Context) {
        if (ready) return
        dir = File(ctx.filesDir, "nova").apply { mkdirs() }
        settings = JsonFile(dir, "settings") { defaultSettings() }
        bookmarks = JsonFile(dir, "bookmarks") { defaultBookmarks() }
        history = JsonFile(dir, "history") { JSONArray() }
        downloads = JsonFile(dir, "downloads") { JSONArray() }
        stats = JsonFile(dir, "stats") { JSONObject("""{"ads":0,"trackers":0,"youtube":0,"popups":0}""") }
        allowlist = JsonFile(dir, "allowlist") { JSONArray() }
        tabs = JsonFile(dir, "tabs") { JSONObject("""{"tabs":[],"active":0}""") }
        ready = true
    }

    fun bool(k: String) = settings.obj.optBoolean(k, defaultSettings().optBoolean(k))
    fun string(k: String): String = settings.obj.optString(k, defaultSettings().optString(k))

    @Volatile var allowSet: Set<String> = emptySet()
    fun refreshAllow() { allowSet = (0 until allowlist.arr.length()).map { allowlist.arr.getString(it) }.toSet() }
    fun isAllowlisted(host: String?): Boolean { val h = (host ?: "").lowercase().removePrefix("www."); return h.isNotEmpty() && h in allowSet }

    fun addHistory(url: String, title: String) {
        if (!url.startsWith("http")) return
        val h = history.arr
        val now = System.currentTimeMillis()
        if (h.length() > 0) {
            val first = h.getJSONObject(0)
            if (first.optString("url") == url && now - first.optLong("time") < 60000) { first.put("time", now); if (title.isNotEmpty()) first.put("title", title); history.save(); return }
        }
        val e = JSONObject().put("id", now + (0..999).random()).put("url", url).put("title", title).put("time", now)
        val n = JSONArray().put(e)
        for (i in 0 until minOf(h.length(), 4999)) n.put(h.get(i))
        history.value = n; history.save()
    }
    fun updateHistoryTitle(url: String, title: String) {
        if (title.isEmpty()) return
        val h = history.arr
        for (i in 0 until minOf(h.length(), 20)) { val e = h.getJSONObject(i); if (e.optString("url") == url) { e.put("title", title); history.save(); return } }
    }
    fun recent(): JSONArray {
        val seen = HashSet<String>(); val out = JSONArray(); val h = history.arr
        for (i in 0 until h.length()) {
            val e = h.getJSONObject(i); val host = hostOf(e.optString("url"))
            if (!seen.add(host)) continue
            out.put(e); if (out.length() >= 8) break
        }
        return out
    }
    @Synchronized fun count(kind: String, n: Int = 1) { stats.obj.put(kind, stats.obj.optInt(kind) + n); stats.save() }
    fun flushAll() = listOf(settings, bookmarks, history, downloads, stats, allowlist, tabs).forEach { it.saveNow() }
}

object I18n {
    var strings = JSONObject()
    var languages = JSONArray()
    fun load(ctx: Context) {
        fun read(p: String) = ctx.assets.open(p).bufferedReader().use { it.readText() }
        languages = JSONArray(read("shared/i18n/languages.json"))
        val base = JSONObject(read("shared/i18n/fr.json"))
        val lang = Store.string("language").filter { it.isLetter() || it == '-' }
        if (lang != "fr") try { val cur = JSONObject(read("shared/i18n/$lang.json")); cur.keys().forEach { base.put(it, cur.get(it)) } } catch (_: Exception) {}
        strings = base
    }
}

fun L(key: String, vararg vars: Pair<String, Any>): String {
    var s = I18n.strings.optString(key, key)
    for ((k, v) in vars) s = s.replace("{$k}", v.toString())
    return s
}

fun hostOf(u: String?): String = try { (android.net.Uri.parse(u ?: "").host ?: "").lowercase() } catch (_: Exception) { "" }

val searchEngines = mapOf(
    "google" to "https://www.google.com/search?q=", "bing" to "https://www.bing.com/search?q=",
    "duckduckgo" to "https://duckduckgo.com/?q=", "ecosia" to "https://www.ecosia.org/search?q="
)

/** Saisie de la barre d'adresse → URL (adresse ou recherche). */
fun urlFromInput(input: String): String? {
    val s = input.trim()
    if (s.isEmpty()) return null
    if (Regex("^[a-zA-Z][a-zA-Z0-9+.-]*://").containsMatchIn(s) || Regex("^(about|nova|mailto|tel):", RegexOption.IGNORE_CASE).containsMatchIn(s)) return s
    val host = !s.contains(' ') && (Regex("^localhost(:\\d+)?(/|$)", RegexOption.IGNORE_CASE).containsMatchIn(s) ||
            Regex("^\\d{1,3}(\\.\\d{1,3}){3}(:\\d+)?(/|$)").containsMatchIn(s) || Regex("^[^\\s/]+\\.[a-zA-Z]{2,}(:\\d+)?(/.*)?$").matches(s))
    if (host) return "https://$s"
    return (searchEngines[Store.string("searchEngine")] ?: searchEngines["google"]!!) + java.net.URLEncoder.encode(s, "UTF-8")
}
