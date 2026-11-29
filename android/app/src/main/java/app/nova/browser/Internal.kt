package app.nova.browser

import android.content.Context
import android.net.Uri
import android.webkit.WebResourceResponse
import androidx.webkit.WebViewAssetLoader

/** Pages internes : affichées « nova://… », servies depuis les ressources de l'APK. */
object Internal {
    const val ORIGIN = "https://appassets.androidplatform.net"
    const val BASE = "$ORIGIN/pages/"
    private val map = mapOf("newtab" to "newtab.html", "private" to "newtab.html?private=1", "settings" to "settings.html",
        "history" to "library.html?view=history", "bookmarks" to "library.html?view=bookmarks", "downloads" to "library.html?view=downloads",
        "setup" to "setup.html", "warning" to "warning.html")

    /** nova://x/?q → URL réelle */
    fun toReal(url: String): String {
        if (!url.startsWith("nova://")) return url
        val u = Uri.parse(url)
        val page = map[u.host ?: ""] ?: return BASE + "newtab.html"
        val q = u.encodedQuery
        return BASE + page + (if (q.isNullOrEmpty()) "" else (if (page.contains('?')) "&" else "?") + q)
    }
    /** URL réelle → nova://x */
    fun toDisplay(url: String?): String {
        if (url == null || !url.startsWith(BASE)) return url ?: ""
        val u = Uri.parse(url)
        val file = u.lastPathSegment ?: ""
        val name = when {
            file == "newtab.html" && u.getQueryParameter("private") == "1" -> "private"
            file == "library.html" -> u.getQueryParameter("view") ?: "bookmarks"
            else -> file.removeSuffix(".html")
        }
        val extra = if (name == "warning") "?url=" + Uri.encode(u.getQueryParameter("url") ?: "") else ""
        return "nova://$name/$extra"
    }
    fun isInternal(url: String?) = url != null && (url.startsWith(BASE) || url.startsWith("nova://"))

    fun loader(ctx: Context): WebViewAssetLoader = WebViewAssetLoader.Builder()
        .addPathHandler("/pages/") { path ->
            try {
                val clean = path.substringBefore('?')
                if (clean.contains("..")) null else {
                    val mime = when (clean.substringAfterLast('.')) { "html" -> "text/html"; "js" -> "text/javascript"; "css" -> "text/css"; "svg" -> "image/svg+xml"; "png" -> "image/png"; else -> "application/octet-stream" }
                    WebResourceResponse(mime, "utf-8", ctx.assets.open("shared/pages/$clean"))
                }
            } catch (e: Exception) { null }
        }.build()
}
