package app.nova.browser

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.net.Uri
import android.os.Message
import android.view.View
import android.webkit.*
import androidx.webkit.*
import org.json.JSONObject

/** Un onglet : une WebView (créée à la demande pour les onglets restaurés). */
class Tab(val act: MainActivity, val isPrivate: Boolean, var url: String, var title: String = "") {
    val id = nextId++
    var webView: WebView? = null
    var thumb: Bitmap? = null
    var loading = false
    var progress = 0
    var blocked = 0
    var ytBlocked = 0
    var bridgeProxy: JavaScriptReplyProxy? = null
    @Volatile var pageHost = ""
    private var scriptHandler: ScriptHandler? = null
    var desktopMode = false

    companion object { var nextId = 1 }

    val displayUrl get() = Internal.toDisplay(webView?.url ?: url)

    @SuppressLint("SetJavaScriptEnabled")
    fun ensureWebView(): WebView {
        webView?.let { return it }
        val wv = WebView(act)
        if (isPrivate && WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
            try { ProfileStore.getInstance().getOrCreateProfile(MainActivity.PRIVATE_PROFILE); WebViewCompat.setProfile(wv, MainActivity.PRIVATE_PROFILE) } catch (_: Exception) {}
        }
        webView = wv
        wv.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = true
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = false
            builtInZoomControls = true; displayZoomControls = false
            loadWithOverviewMode = true; useWideViewPort = true
            allowFileAccess = false; allowContentAccess = false
            safeBrowsingEnabled = Store.bool("safeBrowsing")
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            if (isPrivate) { cacheMode = WebSettings.LOAD_NO_CACHE; setGeolocationEnabled(false) }
            userAgentString = userAgentString.replace("; wv)", ")").replace(Regex("Version/\\S+ "), "")
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.ALGORITHMIC_DARKENING)) WebSettingsCompat.setAlgorithmicDarkeningAllowed(wv.settings, false)
        act.applyCookiePolicy(wv)
        wv.isFocusable = true; wv.isFocusableInTouchMode = true
        wv.overScrollMode = View.OVER_SCROLL_IF_CONTENT_SCROLLS
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.addWebMessageListener(wv, "novaBridge", setOf(Internal.ORIGIN)) { _, msg, _, isMain, proxy ->
                if (isMain) { bridgeProxy = proxy; act.bridge.onMessage(this, msg.data ?: "", proxy) }
            }
            WebViewCompat.addWebMessageListener(wv, "novaStats", setOf("*")) { _, msg, _, isMain, _ ->
                if (isMain) act.onStats(this, msg.data ?: "")
            }
        }
        installPageScript()
        wv.webViewClient = Client()
        wv.webChromeClient = Chrome()
        wv.setDownloadListener { u, ua, cd, mime, _ -> act.download(this, u, ua, cd, mime) }
        return wv
    }

    /** Script de début de document : CSS de masquage générique, GPC, pop-ups, YouTube. */
    fun installPageScript() {
        val wv = webView ?: return
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return
        scriptHandler?.remove()
        scriptHandler = WebViewCompat.addDocumentStartJavaScript(wv, act.pageScript(), setOf("*"))
    }

    fun load(u: String) {
        val wv = ensureWebView()
        url = u
        val real = Internal.toReal(u)
        if (real.startsWith("http") && Store.bool("doNotTrack")) wv.loadUrl(real, mapOf("DNT" to "1", "Sec-GPC" to "1")) else wv.loadUrl(real)
    }

    fun destroy() {
        scriptHandler?.remove()
        webView?.let { it.stopLoading(); it.webChromeClient = null; (it.parent as? android.view.ViewGroup)?.removeView(it); it.destroy() }
        webView = null
    }

    inner class Client : WebViewClientCompat() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val u = request.url.toString()
            if (u.startsWith(Internal.ORIGIN)) return act.assetLoader.shouldInterceptRequest(request.url)
            if (request.isForMainFrame) return null
            val kind = Blocker.check(u, pageHost) ?: return null
            act.runOnUiThread { act.countBlocked(this@Tab, kind) }
            return Blocker.empty
        }
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            val uri = request.url
            val scheme = uri.scheme?.lowercase() ?: return true
            if (scheme == "nova") { if (Internal.isInternal(view.url)) load(uri.toString()); return true }
            if (scheme != "http" && scheme != "https" && scheme != "about" && scheme != "data" && scheme != "blob") {
                act.openExternal(uri); return true
            }
            if (request.isForMainFrame && Store.bool("safeBrowsing") && Blocker.isMalware(uri.host?.lowercase() ?: "")) {
                load("nova://warning/?url=" + Uri.encode(uri.toString())); return true
            }
            return false
        }
        override fun onPageStarted(view: WebView, u: String, favicon: Bitmap?) {
            if (!u.startsWith(Internal.ORIGIN) && Store.bool("safeBrowsing") && Blocker.isMalware(hostOf(u))) {
                view.stopLoading(); load("nova://warning/?url=" + Uri.encode(u)); return
            }
            pageHost = hostOf(u)
            url = Internal.toDisplay(u)
            blocked = 0; ytBlocked = 0; loading = true
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT) && u.startsWith("http")) view.evaluateJavascript(act.pageScript(), null)
            act.tabChanged(this@Tab)
        }
        override fun onPageCommitVisible(view: WebView, u: String) {
            val css = if (u.startsWith("http")) Blocker.siteCss(hostOf(u)) else ""
            if (css.isNotEmpty()) view.evaluateJavascript("(function(){var s=document.createElement('style');s.textContent=${JSONObject.quote(css)};(document.head||document.documentElement).appendChild(s)})()", null)
        }
        override fun onPageFinished(view: WebView, u: String) {
            loading = false
            url = Internal.toDisplay(u)
            title = view.title ?: title
            if (!isPrivate && u.startsWith("http")) Store.addHistory(u, view.title ?: "")
            act.tabChanged(this@Tab); act.saveSessionSoon()
        }
        override fun doUpdateVisitedHistory(view: WebView, u: String, isReload: Boolean) { url = Internal.toDisplay(u); act.tabChanged(this@Tab) }
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            act.runOnUiThread { act.rendererCrashed(this@Tab) }
            return true
        }
    }

    inner class Chrome : WebChromeClient() {
        override fun onProgressChanged(view: WebView, p: Int) { progress = p; act.progressChanged(this@Tab) }
        override fun onReceivedTitle(view: WebView, t: String?) {
            title = t ?: ""; if (!isPrivate) view.url?.let { Store.updateHistoryTitle(it, title) }
            act.tabChanged(this@Tab)
        }
        override fun onCreateWindow(view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message): Boolean {
            if (!isUserGesture && Store.bool("popups") && !Store.isAllowlisted(pageHost)) { act.countBlocked(this@Tab, "popups"); act.toast(L("ui.popupBlocked")); return false }
            val t = act.newTab(null, isPrivate, background = false, fromPopup = true)
            val wv = t.ensureWebView()
            (resultMsg.obj as WebView.WebViewTransport).webView = wv
            resultMsg.sendToTarget()
            return true
        }
        override fun onCloseWindow(window: WebView) { act.closeTab(this@Tab) }
        override fun onShowCustomView(v: View, cb: CustomViewCallback) { act.showFullscreen(v, cb) }
        override fun onHideCustomView() { act.hideFullscreen() }
        override fun onShowFileChooser(w: WebView, cb: ValueCallback<Array<Uri>>, p: FileChooserParams): Boolean = act.chooseFile(cb, p)
        override fun onPermissionRequest(request: PermissionRequest) { act.askPermission(this@Tab, request) }
        override fun onGeolocationPermissionsShowPrompt(origin: String, cb: GeolocationPermissions.Callback) { act.askGeolocation(origin, cb) }
    }
}
