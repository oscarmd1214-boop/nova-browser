package app.nova.browser

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlertDialog
import android.app.DownloadManager
import android.app.UiModeManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.util.TypedValue
import android.view.*
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.webkit.*
import android.widget.*
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.core.view.drawToBitmap
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewAssetLoader
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONArray
import org.json.JSONObject
import kotlin.concurrent.thread

class MainActivity : ComponentActivity() {
    companion object { const val PRIVATE_PROFILE = "nova-private" }

    val tabs = mutableListOf<Tab>()
    var current: Tab? = null
    lateinit var bridge: Bridge
    lateinit var assetLoader: WebViewAssetLoader
    var setupVisible = false
    private val handler = Handler(Looper.getMainLooper())
    private val closedTabs = ArrayDeque<String>()

    private lateinit var root: FrameLayout
    private lateinit var column: LinearLayout
    private lateinit var content: FrameLayout
    private lateinit var topArea: LinearLayout
    private lateinit var bottomArea: LinearLayout
    private lateinit var tabStrip: LinearLayout
    private lateinit var tabStripScroll: HorizontalScrollView
    private lateinit var pill: LinearLayout
    private lateinit var address: EditText
    private lateinit var shieldBtn: TextView
    private lateinit var reloadBtn: ImageButton
    private lateinit var starBtn: ImageButton
    private lateinit var backBtn: ImageButton
    private lateinit var fwdBtn: ImageButton
    private lateinit var tabsBtn: TextView
    private lateinit var menuBtn: ImageButton
    private lateinit var progress: View
    private lateinit var findBar: LinearLayout
    private lateinit var findInput: EditText
    private lateinit var toastView: TextView
    private lateinit var switcher: FrameLayout
    private var setupWeb: WebView? = null
    private var fullscreenView: View? = null
    private var fullscreenCb: WebChromeClient.CustomViewCallback? = null
    private var suggest: ListPopupWindow? = null
    private var editing = false
    private var isTablet = false
    private var dark = false

    // Couleurs de l'interface
    private var cBg = 0; private var cPill = 0; private var cIcon = 0; private var cText = 0; private var cText2 = 0
    private val accent = Color.parseColor("#6C5CFF")

    private val fileChooser = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
        fileCb?.onReceiveValue(WebChromeClient.FileChooserParams.parseResult(r.resultCode, r.data)); fileCb = null
    }
    private var fileCb: ValueCallback<Array<Uri>>? = null
    private var pendingPermission: ((Boolean) -> Unit)? = null
    private val permLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { res ->
        pendingPermission?.invoke(res.values.all { it }); pendingPermission = null
    }

    private fun dp(v: Number) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    // ======================= Cycle de vie =======================
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Store.init(this); Store.refreshAllow()
        I18n.load(this)
        applyNightMode()
        bridge = Bridge(this)
        assetLoader = Internal.loader(this)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        isTablet = resources.configuration.smallestScreenWidthDp >= 600
        buildUi()
        thread { Blocker.load(this); runOnUiThread { reinstallScripts() } }
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                when {
                    fullscreenView != null -> hideFullscreen()
                    switcher.visibility == View.VISIBLE -> hideSwitcher()
                    findBar.visibility == View.VISIBLE -> closeFind()
                    editing -> { address.clearFocus(); hideKeyboard() }
                    current?.webView?.canGoBack() == true -> current?.webView?.goBack()
                    current != null && tabs.size > 1 && current!!.webView?.canGoBack() != true && current!!.isPrivate -> closeTab(current!!)
                    else -> { isEnabled = false; onBackPressedDispatcher.onBackPressed(); isEnabled = true }
                }
            }
        })
        if (!Store.bool("setupDone")) showSetup() else restoreSession()
        handleIntent(intent)
        if (BuildConfig_DEBUG && intent?.getStringExtra("nova_selftest") != null) SelfTest.run(this, intent.getStringExtra("nova_selftest")!!)
    }
    private val BuildConfig_DEBUG get() = (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0

    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); handleIntent(intent) }
    private fun handleIntent(i: Intent?) {
        val u = when (i?.action) {
            Intent.ACTION_VIEW -> i.dataString
            Intent.ACTION_WEB_SEARCH -> i.getStringExtra("query")?.let { urlFromInput(it) }
            else -> null
        } ?: return
        if (u.startsWith("http")) { if (setupVisible) pendingIntentUrl = u else newTab(u, false) }
    }
    private var pendingIntentUrl: String? = null

    override fun onPause() { super.onPause(); saveSession(); Store.flushAll(); CookieManager.getInstance().flush() }
    override fun onDestroy() {
        if (isFinishing && Store.bool("clearOnExit")) {
            Store.history.value = JSONArray(); Store.tabs.value = JSONObject("""{"tabs":[],"active":0}""")
            CookieManager.getInstance().removeAllCookies(null); WebStorage.getInstance().deleteAllData()
            tabs.firstOrNull { it.webView != null }?.webView?.clearCache(true)
            Store.flushAll()
        }
        tabs.forEach { it.destroy() }
        super.onDestroy()
    }
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val t = newConfig.smallestScreenWidthDp >= 600
        if (t != isTablet) { isTablet = t; buildUi(); current?.let { showTab(it) } } else applyColors()
    }

    // ======================= Apparence =======================
    private fun applyNightMode() {
        val mode = when (Store.string("theme")) { "light" -> UiModeManager.MODE_NIGHT_NO; "dark" -> UiModeManager.MODE_NIGHT_YES; else -> UiModeManager.MODE_NIGHT_AUTO }
        if (Build.VERSION.SDK_INT >= 31) (getSystemService(UI_MODE_SERVICE) as UiModeManager).setApplicationNightMode(mode)
    }
    private fun computeDark(): Boolean = when (Store.string("theme")) {
        "light" -> false; "dark" -> true
        else -> (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
    }
    private fun applyColors() {
        val priv = current?.isPrivate == true
        dark = computeDark() || priv
        cBg = when { priv -> Color.parseColor("#24203A"); dark -> Color.parseColor("#1C1C1F"); else -> Color.parseColor("#F4F4F8") }
        cPill = when { priv -> Color.parseColor("#3B3560"); dark -> Color.parseColor("#2C2C30"); else -> Color.parseColor("#E6E6EC") }
        cIcon = if (dark) Color.parseColor("#E5E5EA") else Color.parseColor("#3A3A3C")
        cText = if (dark) Color.parseColor("#F5F5F7") else Color.parseColor("#111114")
        cText2 = if (dark) Color.parseColor("#9A9AA2") else Color.parseColor("#6C6C72")
        if (!::root.isInitialized) return
        root.setBackgroundColor(cBg); topArea.setBackgroundColor(cBg); bottomArea.setBackgroundColor(cBg); findBar.setBackgroundColor(cBg)
        (pill.background as GradientDrawable).setColor(cPill)
        address.setTextColor(cText); address.setHintTextColor(cText2)
        for (b in listOf(reloadBtn, starBtn, backBtn, fwdBtn, menuBtn)) b.imageTintList = ColorStateList.valueOf(cIcon)
        tabsBtn.setTextColor(cIcon); (tabsBtn.background as GradientDrawable).setStroke(dp(2), cIcon)
        findInput.setTextColor(cText)
        val c = WindowInsetsControllerCompat(window, window.decorView)
        c.isAppearanceLightStatusBars = !dark; c.isAppearanceLightNavigationBars = !dark
        renderTabStrip()
    }

    // ======================= Construction de l'interface =======================
    private fun iconButton(res: Int, desc: String, onClick: () -> Unit) = ImageButton(this).apply {
        setImageResource(res); contentDescription = desc; background = rippleBg(); scaleType = ImageView.ScaleType.CENTER
        setPadding(dp(10), dp(10), dp(10), dp(10)); setOnClickListener { onClick() }
        layoutParams = LinearLayout.LayoutParams(dp(46), dp(46))
    }
    private fun rippleBg(): android.graphics.drawable.Drawable {
        val tv = TypedValue(); theme.resolveAttribute(android.R.attr.selectableItemBackgroundBorderless, tv, true)
        return getDrawable(tv.resourceId)!!
    }
    private fun rounded(color: Int, radius: Float) = GradientDrawable().apply { setColor(color); cornerRadius = dp(radius) .toFloat() }

    @SuppressLint("ClickableViewAccessibility")
    private fun buildUi() {
        val old = if (::content.isInitialized) content else null
        old?.removeAllViews()
        root = FrameLayout(this)
        column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        topArea = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        bottomArea = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        content = FrameLayout(this)
        progress = View(this).apply { background = GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT, intArrayOf(Color.parseColor("#5B6CFF"), Color.parseColor("#B54BE0"))); pivotX = 0f; scaleX = 0f }

        // Barre d'adresse (pilule)
        shieldBtn = TextView(this).apply {
            setCompoundDrawablesWithIntrinsicBounds(R.drawable.ic_shield, 0, 0, 0); compoundDrawablePadding = dp(2)
            compoundDrawableTintList = ColorStateList.valueOf(Color.parseColor("#30C15B")); setTextColor(Color.parseColor("#30C15B"))
            textSize = 11f; typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(12), 0, dp(4), 0)
            contentDescription = L("ui.shield.title"); setOnClickListener { v -> showShield(v) }
        }
        address = EditText(this).apply {
            background = null; isSingleLine = true; textSize = 15f; hint = L("newtab.placeholder"); gravity = Gravity.CENTER
            inputType = InputType.TYPE_TEXT_VARIATION_URI; imeOptions = EditorInfo.IME_ACTION_GO or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            setSelectAllOnFocus(true); setPadding(dp(6), 0, dp(6), 0)
            setOnFocusChangeListener { _, f -> editing = f; gravity = if (f) Gravity.START or Gravity.CENTER_VERTICAL else Gravity.CENTER; if (f) setText(current?.displayUrl?.let { if (it.startsWith("nova://newtab") || it.startsWith("nova://private")) "" else it } ?: ""); if (f) selectAll() else { suggest?.dismiss(); refreshChrome() } }
            setOnEditorActionListener { _, a, e -> if (a == EditorInfo.IME_ACTION_GO || e?.keyCode == KeyEvent.KEYCODE_ENTER) { submitAddress(text.toString()); true } else false }
            addTextChangedListener(object : android.text.TextWatcher {
                override fun afterTextChanged(s: android.text.Editable?) { if (editing && hasFocus()) updateSuggestions(s.toString()) }
                override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            })
        }
        reloadBtn = iconButton(R.drawable.ic_reload, L("ui.reload")) { val w = current?.webView; if (current?.loading == true) w?.stopLoading() else w?.reload() }
        starBtn = iconButton(R.drawable.ic_star, L("ui.addBookmark")) { toggleBookmark() }
        pill = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; background = rounded(Color.GRAY, 14f)
            addView(shieldBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT))
            addView(address, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
            if (isTablet) addView(starBtn)
            addView(reloadBtn)
        }
        backBtn = iconButton(R.drawable.ic_back, L("ui.back")) { current?.webView?.goBack() }
        fwdBtn = iconButton(R.drawable.ic_forward, L("ui.forward")) { current?.webView?.goForward() }
        menuBtn = iconButton(R.drawable.ic_menu, L("ui.menu")) { showMenu(menuBtn) }
        tabsBtn = TextView(this).apply {
            gravity = Gravity.CENTER; textSize = 12f; typeface = Typeface.DEFAULT_BOLD; contentDescription = L("ui.tabs")
            background = GradientDrawable().apply { cornerRadius = dp(6).toFloat(); setColor(Color.TRANSPARENT) }
            setOnClickListener { showSwitcher() }
            setOnLongClickListener { showTabMenu(it); true }
        }
        val tabsWrap = FrameLayout(this).apply { addView(tabsBtn, FrameLayout.LayoutParams(dp(24), dp(24), Gravity.CENTER)); layoutParams = LinearLayout.LayoutParams(dp(46), dp(46)) }

        if (isTablet) {
            // Tablette : bandeau d'onglets + barre unique en haut (comme Safari sur iPad)
            tabStrip = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; setPadding(dp(8), dp(4), dp(8), 0) }
            tabStripScroll = HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; addView(tabStrip) }
            val stripRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                addView(tabStripScroll, LinearLayout.LayoutParams(0, dp(44), 1f))
                addView(iconButton(R.drawable.ic_plus, L("ui.newTab")) { newTab(null, current?.isPrivate ?: false) })
            }
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(6), dp(4), dp(6), dp(8))
                addView(backBtn); addView(fwdBtn)
                addView(pill, LinearLayout.LayoutParams(0, dp(44), 1f).apply { marginStart = dp(8); marginEnd = dp(8) })
                addView(iconButton(R.drawable.ic_book, L("ui.bookmarks")) { openInternal("bookmarks") })
                addView(tabsWrap); addView(menuBtn)
            }
            topArea.addView(stripRow); topArea.addView(row)
        } else {
            tabStrip = LinearLayout(this); tabStripScroll = HorizontalScrollView(this)
            // Téléphone : barre d'adresse et boutons en bas (comme Safari sur iPhone)
            val row1 = LinearLayout(this).apply { setPadding(dp(12), dp(8), dp(12), dp(4)); addView(pill, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(46))) }
            val row2 = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER; setPadding(dp(8), 0, dp(8), dp(2))
                val lp = { LinearLayout.LayoutParams(0, dp(46), 1f) }
                addView(backBtn, lp()); addView(fwdBtn, lp())
                addView(iconButton(R.drawable.ic_share, L("ui.share")) { share() }, lp())
                addView(iconButton(R.drawable.ic_book, L("ui.bookmarks")) { openInternal("bookmarks") }, lp())
                tabsWrap.layoutParams = lp(); addView(tabsWrap)
                addView(menuBtn, lp())
            }
            bottomArea.addView(row1); bottomArea.addView(row2)
        }

        findInput = EditText(this).apply { hint = L("ui.findPlaceholder"); isSingleLine = true; imeOptions = EditorInfo.IME_ACTION_SEARCH; background = rounded(Color.parseColor("#33888888"), 10f); setPadding(dp(12), dp(6), dp(12), dp(6))
            addTextChangedListener(object : android.text.TextWatcher {
                override fun afterTextChanged(s: android.text.Editable?) { current?.webView?.findAllAsync(s.toString()) }
                override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            }) }
        val findCount = TextView(this).apply { setPadding(dp(8), 0, dp(4), 0); setTextColor(Color.GRAY) }
        findBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(10), dp(4), dp(4), dp(4)); visibility = View.GONE
            addView(findInput, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)); addView(findCount)
            addView(iconButton(R.drawable.ic_back, "↑") { current?.webView?.findNext(false) }.apply { rotation = 90f })
            addView(iconButton(R.drawable.ic_back, "↓") { current?.webView?.findNext(true) }.apply { rotation = -90f })
            addView(iconButton(R.drawable.ic_close, L("ui.done")) { closeFind() })
        }
        findBarCount = findCount

        column.addView(topArea, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        column.addView(findBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        column.addView(progress, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(2.5f)))
        column.addView(content, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        column.addView(bottomArea, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        root.addView(column)
        toastView = TextView(this).apply {
            setTextColor(Color.WHITE); textSize = 14f; setPadding(dp(16), dp(10), dp(16), dp(10)); background = rounded(Color.parseColor("#E6222226"), 14f); alpha = 0f; elevation = dp(8).toFloat()
        }
        root.addView(toastView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_HORIZONTAL or Gravity.TOP).apply { topMargin = dp(120) })
        switcher = FrameLayout(this).apply { visibility = View.GONE; isClickable = true }
        root.addView(switcher, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        setupWeb?.let { (it.parent as? ViewGroup)?.removeView(it); root.addView(it) }
        setContentView(root)
        ViewCompat.setOnApplyWindowInsetsListener(root) { _, ins ->
            val bars = ins.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            val ime = ins.getInsets(WindowInsetsCompat.Type.ime())
            column.setPadding(bars.left, bars.top, bars.right, maxOf(bars.bottom, ime.bottom))
            switcher.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            ins
        }
        applyColors()
        refreshChrome()
    }
    private var findBarCount: TextView? = null

    // ======================= Onglets =======================
    fun newTab(url: String?, isPrivate: Boolean, background: Boolean = false, fromPopup: Boolean = false, lazy: Boolean = false, title: String = ""): Tab {
        if (isPrivate && !WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) && tabs.none { it.isPrivate }) toast(L("newtab.private.title") + " : WebView ancienne, cookies partagés")
        val t = Tab(this, isPrivate, url ?: if (isPrivate) "nova://private/" else "nova://newtab/", title)
        val idx = current?.let { tabs.indexOf(it) + 1 } ?: tabs.size
        tabs.add(idx.coerceIn(0, tabs.size), t)
        if (!lazy && !fromPopup) t.load(t.url)
        if (!background) showTab(t) else renderTabStrip()
        if (url == null && !fromPopup && !background) handler.postDelayed({ address.requestFocus(); showKeyboard() }, 300)
        saveSessionSoon()
        return t
    }
    fun showTab(t: Tab) {
        current?.let { prev -> if (prev !== t) prev.webView?.let { w -> if (w.width > 0) try { prev.thumb = w.drawToBitmap(Bitmap.Config.RGB_565).let { b -> Bitmap.createScaledBitmap(b, b.width / 3, b.height / 3, true) } } catch (_: Exception) {}; w.onPause() } }
        current = t
        val wv = t.ensureWebView()
        if (wv.url == null && t.url.isNotEmpty()) t.load(t.url)
        wv.onResume()
        content.removeAllViews()
        (wv.parent as? ViewGroup)?.removeView(wv)
        content.addView(wv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        applyColors(); refreshChrome(); saveSessionSoon()
    }
    fun closeTab(t: Tab) {
        val i = tabs.indexOf(t); if (i < 0) return
        if (!t.isPrivate && !t.url.startsWith("nova:")) closedTabs.addLast(t.url)
        tabs.removeAt(i)
        val wasCurrent = t === current
        t.destroy()
        if (t.isPrivate && tabs.none { it.isPrivate }) clearPrivate()
        if (tabs.isEmpty()) { current = null; newTab(null, false, background = switcher.visibility == View.VISIBLE).also { if (switcher.visibility == View.VISIBLE) { current = it } } }
        else if (wasCurrent) showTab(tabs[minOf(i, tabs.size - 1)])
        if (switcher.visibility == View.VISIBLE) renderSwitcher()
        renderTabStrip(); saveSessionSoon()
    }
    private fun clearPrivate() {
        if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) try {
            val p = ProfileStore.getInstance().getProfile(PRIVATE_PROFILE)
            p?.cookieManager?.removeAllCookies(null); p?.webStorage?.deleteAllData()
            handler.postDelayed({ try { ProfileStore.getInstance().deleteProfile(PRIVATE_PROFILE) } catch (_: Exception) {} }, 500)
        } catch (_: Exception) {}
    }
    fun openInternal(page: String) {
        val u = "nova://$page/"
        tabs.firstOrNull { it.displayUrl.startsWith("nova://$page") }?.let { showTab(it); return }
        val c = current
        if (c != null && !c.isPrivate && c.displayUrl.startsWith("nova://newtab")) c.load(u) else newTab(u, false)
    }

    fun tabChanged(t: Tab) { if (t === current) refreshChrome() else renderTabStrip() }
    fun progressChanged(t: Tab) {
        if (t !== current) return
        val p = if (t.loading) t.progress / 100f else 1f
        progress.animate().scaleX(p).alpha(if (p >= 1f) 0f else 1f).setDuration(200).withEndAction { if (p >= 1f) progress.scaleX = 0f }.start()
    }
    fun rendererCrashed(t: Tab) { val u = t.url; t.destroy(); if (t === current) { t.load(u); showTab(t) } }

    fun refreshChrome() {
        if (!::address.isInitialized) return
        val t = current
        val u = t?.displayUrl ?: ""
        backBtn.isEnabled = t?.webView?.canGoBack() == true; backBtn.alpha = if (backBtn.isEnabled) 1f else .35f
        fwdBtn.isEnabled = t?.webView?.canGoForward() == true; fwdBtn.alpha = if (fwdBtn.isEnabled) 1f else .35f
        reloadBtn.setImageResource(if (t?.loading == true) R.drawable.ic_stop else R.drawable.ic_reload)
        val internal = u.startsWith("nova:") || u.isEmpty()
        shieldBtn.visibility = if (internal) View.GONE else View.VISIBLE
        val host = hostOf(u).removePrefix("www.")
        val allowed = Store.isAllowlisted(host)
        val col = if (allowed) cText2 else Color.parseColor("#30C15B")
        shieldBtn.setTextColor(col); shieldBtn.compoundDrawableTintList = ColorStateList.valueOf(col)
        shieldBtn.text = if ((t?.blocked ?: 0) > 0) (if (t!!.blocked > 99) "99+" else "${t.blocked}") else ""
        val bm = (0 until Store.bookmarks.arr.length()).any { Store.bookmarks.arr.getJSONObject(it).optString("url") == t?.webView?.url }
        starBtn.setImageResource(R.drawable.ic_star); starBtn.imageTintList = ColorStateList.valueOf(if (bm) Color.parseColor("#FFB800") else cIcon)
        starBtn.visibility = if (internal) View.GONE else View.VISIBLE
        if (!editing) {
            address.setText(when {
                u.startsWith("nova://newtab") || u.startsWith("nova://private") || u.isEmpty() -> ""
                u.startsWith("nova:") -> u.removeSuffix("/")
                else -> (if (u.startsWith("https")) "🔒 " else "") + host
            })
        }
        tabsBtn.text = tabs.count { it.isPrivate == (current?.isPrivate ?: false) }.coerceAtMost(99).toString()
        renderTabStrip()
    }

    private fun renderTabStrip() {
        if (!isTablet || !::tabStrip.isInitialized) return
        tabStrip.removeAllViews()
        for (t in tabs) {
            val sel = t === current
            val v = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(12), 0, dp(2), 0)
                background = rounded(if (sel) (if (t.isPrivate) Color.parseColor("#4B3FA0") else if (dark) Color.parseColor("#3A3A3E") else Color.WHITE) else Color.TRANSPARENT, 10f)
                elevation = if (sel) dp(1).toFloat() else 0f
                val title = TextView(context).apply {
                    text = t.title.ifEmpty { if (t.isPrivate) L("ui.newPrivateTab") else if (t.displayUrl.startsWith("nova://newtab")) L("ui.newTab") else hostOf(t.displayUrl) }
                    isSingleLine = true; ellipsize = android.text.TextUtils.TruncateAt.END; textSize = 13f
                    setTextColor(if (sel) (if (t.isPrivate) Color.WHITE else cText) else if (t.isPrivate) Color.parseColor("#B9AEFF") else cText2)
                }
                addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                addView(ImageButton(context).apply { setImageResource(R.drawable.ic_close); imageTintList = ColorStateList.valueOf(cText2); background = null; setPadding(dp(8), dp(8), dp(8), dp(8)); setOnClickListener { closeTab(t) } }, LinearLayout.LayoutParams(dp(34), dp(34)))
                setOnClickListener { showTab(t) }
            }
            tabStrip.addView(v, LinearLayout.LayoutParams(dp(200), dp(36)).apply { marginEnd = dp(4) })
        }
    }

    // ======================= Vue des onglets =======================
    fun showSwitcher() {
        current?.webView?.let { w -> if (w.width > 0) try { current!!.thumb = w.drawToBitmap(Bitmap.Config.RGB_565).let { Bitmap.createScaledBitmap(it, it.width / 3, it.height / 3, true) } } catch (_: Exception) {} }
        renderSwitcher()
        switcher.alpha = 0f; switcher.scaleX = 1.04f; switcher.scaleY = 1.04f; switcher.visibility = View.VISIBLE
        switcher.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(220).start()
        hideKeyboard()
    }
    fun hideSwitcher() { switcher.animate().alpha(0f).setDuration(160).withEndAction { switcher.visibility = View.GONE }.start() }
    private var switcherPrivate = false
    private fun renderSwitcher() {
        switcherPrivate = current?.isPrivate ?: false
        switcher.removeAllViews()
        switcher.setBackgroundColor(if (switcherPrivate) Color.parseColor("#17142A") else if (dark) Color.parseColor("#111113") else Color.parseColor("#E9E9EF"))
        val cols = if (isTablet) (if (resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) 4 else 3) else 2
        val grid = GridLayout(this).apply { columnCount = cols; setPadding(dp(10), dp(10), dp(10), dp(90)) }
        val w = (resources.displayMetrics.widthPixels - dp(20)) / cols - dp(12)
        for (t in tabs.filter { it.isPrivate == switcherPrivate }) {
            val card = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL; background = rounded(if (dark || switcherPrivate) Color.parseColor("#2C2C30") else Color.WHITE, 16f); clipToOutline = true; elevation = dp(3).toFloat()
                if (t === current) foreground = GradientDrawable().apply { cornerRadius = dp(16).toFloat(); setStroke(dp(3), accent) }
                val head = LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(12), 0, 0, 0)
                    addView(TextView(context).apply { text = t.title.ifEmpty { L("ui.newTab") }; isSingleLine = true; ellipsize = android.text.TextUtils.TruncateAt.END; textSize = 13f; typeface = Typeface.DEFAULT_BOLD; setTextColor(if (dark || switcherPrivate) Color.WHITE else Color.BLACK) }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                    addView(ImageButton(context).apply { setImageResource(R.drawable.ic_close); imageTintList = ColorStateList.valueOf(Color.GRAY); background = null; contentDescription = L("ui.closeTab"); setOnClickListener { closeTab(t) } }, LinearLayout.LayoutParams(dp(40), dp(40)))
                }
                addView(head)
                addView(ImageView(context).apply {
                    scaleType = ImageView.ScaleType.CENTER_CROP
                    if (t.thumb != null) setImageBitmap(t.thumb) else { setImageResource(R.mipmap.ic_launcher); scaleType = ImageView.ScaleType.CENTER; setBackgroundColor(Color.parseColor("#22888888")) }
                }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, (w * 1.15).toInt()))
                setOnClickListener { showTab(t); hideSwitcher() }
            }
            grid.addView(card, GridLayout.LayoutParams().apply { width = w; setMargins(dp(6), dp(6), dp(6), dp(6)) })
        }
        val scroll = ScrollView(this).apply { addView(grid) }
        switcher.addView(scroll, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), dp(8), dp(16), dp(8))
            background = rounded(if (dark || switcherPrivate) Color.parseColor("#EE2C2C30") else Color.parseColor("#EEFFFFFF"), 22f); elevation = dp(8).toFloat()
            val tc = if (dark || switcherPrivate) Color.WHITE else Color.BLACK
            addView(TextView(context).apply { text = if (switcherPrivate) L("ui.private") else L("ui.tabs"); setTextColor(if (switcherPrivate) Color.parseColor("#B9AEFF") else accent); textSize = 15f; typeface = Typeface.DEFAULT_BOLD; setPadding(dp(8), dp(10), dp(8), dp(10))
                setOnClickListener { val target = tabs.lastOrNull { it.isPrivate != switcherPrivate }; if (target != null) { showTab(target); renderSwitcher() } else { newTab(null, !switcherPrivate, background = true).also { showTab(it); renderSwitcher() } } } })
            addView(View(context), LinearLayout.LayoutParams(0, 1, 1f))
            addView(ImageButton(context).apply { setImageResource(R.drawable.ic_plus); imageTintList = ColorStateList.valueOf(tc); background = null; contentDescription = L("ui.newTab"); setOnClickListener { hideSwitcher(); newTab(null, switcherPrivate) } }, LinearLayout.LayoutParams(dp(48), dp(44)))
            addView(View(context), LinearLayout.LayoutParams(0, 1, 1f))
            addView(TextView(context).apply { text = L("ui.done"); setTextColor(accent); textSize = 15f; typeface = Typeface.DEFAULT_BOLD; setPadding(dp(8), dp(10), dp(8), dp(10)); setOnClickListener { hideSwitcher() } })
        }
        switcher.addView(bar, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply { setMargins(dp(16), 0, dp(16), dp(16)) })
    }

    // ======================= Barre d'adresse =======================
    private fun submitAddress(text: String) {
        val u = urlFromInput(text) ?: return
        suggest?.dismiss()
        address.clearFocus(); hideKeyboard()
        val t = current ?: newTab(u, false).also { return }
        t.load(u)
        t.webView?.requestFocus()
    }
    private fun updateSuggestions(q: String) {
        val s = q.trim()
        if (s.isEmpty()) { suggest?.dismiss(); return }
        val items = mutableListOf<Pair<String, String>>()
        val engine = Store.string("searchEngine")
        val name = mapOf("google" to "Google", "bing" to "Bing", "duckduckgo" to "DuckDuckGo", "ecosia" to "Ecosia")[engine] ?: "Google"
        items.add("🔍  $s — $name" to (searchEngines[engine] ?: searchEngines["google"]!!) + java.net.URLEncoder.encode(s, "UTF-8"))
        val seen = HashSet<String>(); val ql = s.lowercase()
        for (arr in listOf(Store.bookmarks.arr, Store.history.arr)) for (i in 0 until arr.length()) {
            if (items.size >= 7) break
            val e = arr.getJSONObject(i); val u = e.optString("url")
            if (u in seen) continue
            if ((e.optString("title") + " " + u).lowercase().contains(ql)) { seen.add(u); items.add((e.optString("title").ifEmpty { u }) + "\n" + hostOf(u) to u) }
        }
        val p = suggest ?: ListPopupWindow(this).also { suggest = it; it.anchorView = pill; it.isModal = false; it.inputMethodMode = ListPopupWindow.INPUT_METHOD_NEEDED; it.setBackgroundDrawable(rounded(if (dark) Color.parseColor("#2C2C30") else Color.WHITE, 14f)) }
        p.setAdapter(object : ArrayAdapter<Pair<String, String>>(this, android.R.layout.simple_list_item_1, items) {
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View = (super.getView(position, convertView, parent) as TextView).apply {
                text = getItem(position)!!.first; setTextColor(cText); textSize = 14f; maxLines = 2
            }
        })
        p.setOnItemClickListener { _, _, pos, _ -> val u = items[pos].second; p.dismiss(); address.clearFocus(); hideKeyboard(); current?.load(u) }
        p.width = pill.width
        if (!isTablet) p.setDropDownGravity(Gravity.START)
        if (!p.isShowing) p.show() else p.show()
    }
    private fun hideKeyboard() { (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).hideSoftInputFromWindow(root.windowToken, 0) }
    private fun showKeyboard() { (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(address, InputMethodManager.SHOW_IMPLICIT) }

    // ======================= Menus =======================
    private fun showMenu(anchor: View) {
        val m = PopupMenu(this, anchor)
        val items = listOf(L("ui.newTab"), L("ui.newPrivateTab"), L("ui.addBookmark"), L("ui.bookmarks"), L("ui.history"), L("ui.downloads"),
            L("ui.findInPage"), L("ui.desktopSite"), L("ui.share"), L("ui.copyLink"), L("ui.reopenTab"), L("ui.settings"))
        items.forEachIndexed { i, s -> m.menu.add(0, i, i, s).apply { if (i == 7) { isCheckable = true; isChecked = current?.desktopMode == true } } }
        m.setOnMenuItemClickListener {
            when (it.itemId) {
                0 -> newTab(null, current?.isPrivate ?: false); 1 -> newTab(null, true); 2 -> toggleBookmark(); 3 -> openInternal("bookmarks")
                4 -> openInternal("history"); 5 -> openInternal("downloads"); 6 -> openFind(); 7 -> toggleDesktop(); 8 -> share()
                9 -> { (getSystemService(CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("url", current?.webView?.url ?: "")); toast("✓") }
                10 -> closedTabs.removeLastOrNull()?.let { u -> newTab(u, false) }
                11 -> openInternal("settings")
            }
            true
        }
        m.show()
    }
    private fun showTabMenu(anchor: View) {
        val m = PopupMenu(this, anchor)
        m.menu.add(0, 0, 0, L("ui.newTab")); m.menu.add(0, 1, 1, L("ui.newPrivateTab")); m.menu.add(0, 2, 2, L("ui.closeTab"))
        m.setOnMenuItemClickListener { when (it.itemId) { 0 -> newTab(null, false); 1 -> newTab(null, true); 2 -> current?.let { t -> closeTab(t) } }; true }
        m.show()
    }
    private fun showShield(anchor: View) {
        val t = current ?: return
        val host = hostOf(t.webView?.url).removePrefix("www.")
        if (host.isEmpty()) return
        val allowed = Store.isAllowlisted(host)
        val m = PopupMenu(this, anchor)
        m.menu.add(0, 0, 0, L("ui.shield.blockedHere", "n" to t.blocked)).isEnabled = false
        if (Blocker.isYouTube(host)) m.menu.add(0, 1, 1, L("ui.shield.youtube", "n" to t.ytBlocked)).isEnabled = false
        m.menu.add(0, 2, 2, if (allowed) L("ui.shield.disabledHere", "host" to host) else L("ui.shield.enabledHere", "host" to host)).isEnabled = false
        m.menu.add(0, 3, 3, if (allowed) L("ui.shield.block") else L("ui.shield.allow"))
        m.menu.add(0, 4, 4, L("ui.settings"))
        m.setOnMenuItemClickListener { if (it.itemId == 3) { setAllowed(host, !allowed); t.webView?.reload() } else if (it.itemId == 4) openInternal("settings"); true }
        m.show()
    }
    fun setAllowed(host: String, allowed: Boolean) {
        val h = host.lowercase().removePrefix("www."); if (h.isEmpty()) return
        val a = JSONArray(); for (i in 0 until Store.allowlist.arr.length()) Store.allowlist.arr.getString(i).let { if (it != h) a.put(it) }
        if (allowed) a.put(h)
        Store.allowlist.value = a; Store.allowlist.save(); Store.refreshAllow()
        reinstallScripts(); refreshChrome()
    }
    private fun toggleBookmark() {
        val t = current ?: return; val u = t.webView?.url ?: return
        if (!u.startsWith("http")) return
        val b = Store.bookmarks.arr
        val i = (0 until b.length()).firstOrNull { b.getJSONObject(it).optString("url") == u }
        if (i != null) b.remove(i) else { b.put(JSONObject().put("id", System.currentTimeMillis()).put("title", t.title.ifEmpty { hostOf(u) }).put("url", u)); toast(L("ui.addBookmark") + " ✓") }
        Store.bookmarks.save(); refreshChrome(); bridge.broadcast("bookmarks", null)
    }
    private fun toggleDesktop() {
        val t = current ?: return; val w = t.webView ?: return
        t.desktopMode = !t.desktopMode
        val ua = WebSettings.getDefaultUserAgent(this).replace("; wv)", ")").replace(Regex("Version/\\S+ "), "")
        w.settings.userAgentString = if (t.desktopMode) "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/" + (Regex("Chrome/([\\d.]+)").find(ua)?.groupValues?.get(1) ?: "140.0.0.0") + " Safari/537.36" else ua
        w.settings.useWideViewPort = true; w.reload()
    }
    private fun share() {
        val u = current?.webView?.url ?: return
        if (!u.startsWith("http")) return
        startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, u), L("ui.share")))
    }
    private fun openFind() { findBar.visibility = View.VISIBLE; findInput.requestFocus(); (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(findInput, 0)
        current?.webView?.setFindListener { a, n, _ -> findBarCount?.text = if (n > 0) L("ui.findResult", "a" to a + 1, "b" to n) else if (findInput.text.isNotEmpty()) L("ui.findNone") else "" } }
    private fun closeFind() { findBar.visibility = View.GONE; current?.webView?.clearMatches(); findInput.setText(""); hideKeyboard() }

    fun toast(s: String) {
        toastView.text = s
        toastView.animate().cancel(); toastView.animate().alpha(1f).setDuration(180).withEndAction { toastView.animate().alpha(0f).setStartDelay(1800).setDuration(300).start() }.start()
    }

    // ======================= Bloqueur et scripts =======================
    fun countBlocked(t: Tab, kind: String) {
        t.blocked++; if (kind == "youtube") t.ytBlocked++
        if (!t.isPrivate) Store.count(kind)
        if (t === current) scheduleChrome()
        scheduleStats()
    }
    private var chromePending = false
    private fun scheduleChrome() { if (chromePending) return; chromePending = true; handler.postDelayed({ chromePending = false; refreshChrome() }, 300) }
    private var statsPending = false
    private fun scheduleStats() { if (statsPending) return; statsPending = true; handler.postDelayed({ statsPending = false; bridge.broadcast("stats", Store.stats.obj) }, 600) }
    fun onStats(t: Tab, data: String) { if (data == "youtube" || data == "popups") { countBlocked(t, data); if (data == "popups") toast(L("ui.popupBlocked")) } }

    private val ytScript by lazy { assets.open("shared/scripts/youtube.js").bufferedReader().use { it.readText() } }
    fun pageScript(): String {
        val cfg = JSONObject().put("gpc", Store.bool("doNotTrack")).put("popups", Store.bool("popups")).put("adblock", Store.bool("adblock"))
            .put("youtube", Store.bool("youtube")).put("allow", Store.allowlist.arr).put("ytHosts", JSONArray(Blocker.ytHosts.toList()))
        return """(function(){
  if (window.__novaPage) return; window.__novaPage = 1;
  if (location.protocol !== 'http:' && location.protocol !== 'https:') return;
  var CFG = $cfg;
  var host = location.hostname.replace(/^www\./, '');
  var allowed = CFG.allow.some(function (h) { return host === h || host.endsWith('.' + h); });
  var report = function (k) { try { window.novaStats && novaStats.postMessage(k); } catch (e) {} };
  window.__novaReport = function (k) { report(k); };
  if (CFG.gpc) { try { Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', { get: function () { return true; }, configurable: true }); } catch (e) {} }
  if (window.top !== window || allowed) return;
  if (CFG.adblock) {
    var css = ${JSONObject.quote(if (Store.bool("adblock")) Blocker.genericCss else "")};
    var add = function () { var s = document.createElement('style'); s.id = 'nova-cosmetic'; s.textContent = css; (document.head || document.documentElement).appendChild(s); };
    if (document.documentElement) add(); else document.addEventListener('readystatechange', add, { once: true });
  }
  var isYT = CFG.ytHosts.some(function (h) { return location.hostname === h || location.hostname.endsWith('.' + h); });
  if (CFG.youtube && isYT) {
    window.__NOVA_YT_RULES__ = ${Blocker.youtube};
    $ytScript
  }
})();"""
    }
    fun reinstallScripts() { tabs.forEach { it.installPageScript() } }
    fun applyCookiePolicy(w: WebView) {
        val mode = Store.string("cookies")
        CookieManager.getInstance().setAcceptCookie(mode != "block-all")
        CookieManager.getInstance().setAcceptThirdPartyCookies(w, mode == "allow-all")
    }

    fun settingsChanged(keys: Set<String>) {
        if ("theme" in keys) { applyNightMode(); applyColors() }
        if ("language" in keys) { buildUi(); current?.let { showTab(it) } }
        if (keys.any { it in setOf("adblock", "youtube", "popups", "doNotTrack") }) reinstallScripts()
        if ("cookies" in keys) tabs.forEach { t -> t.webView?.let { applyCookiePolicy(it) } }
        if ("safeBrowsing" in keys) tabs.forEach { t -> t.webView?.settings?.safeBrowsingEnabled = Store.bool("safeBrowsing") }
        refreshChrome()
    }

    // ======================= NOVA Setup =======================
    @SuppressLint("SetJavaScriptEnabled")
    fun showSetup() {
        if (setupVisible) return
        setupVisible = true
        val w = WebView(this)
        w.settings.javaScriptEnabled = true; w.settings.domStorageEnabled = true
        w.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, r: WebResourceRequest) = assetLoader.shouldInterceptRequest(r.url)
            override fun shouldOverrideUrlLoading(view: WebView, r: WebResourceRequest) = true
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
            WebViewCompat.addWebMessageListener(w, "novaBridge", setOf(Internal.ORIGIN)) { _, msg, _, isMain, proxy -> if (isMain) bridge.onMessage(null, msg.data ?: "", proxy) }
        w.setBackgroundColor(if (computeDark()) Color.BLACK else Color.parseColor("#F2F2F7"))
        w.loadUrl(Internal.BASE + "setup.html")
        setupWeb = w
        root.addView(w, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        ViewCompat.setOnApplyWindowInsetsListener(w) { v, ins -> val b = ins.getInsets(WindowInsetsCompat.Type.systemBars()); v.setPadding(0, b.top, 0, b.bottom); ins }
    }
    fun finishSetup() {
        handler.postDelayed({
            val w = setupWeb ?: return@postDelayed
            w.animate().alpha(0f).setDuration(350).withEndAction {
                root.removeView(w); w.destroy(); setupWeb = null; setupVisible = false
                if (tabs.isEmpty()) restoreSession()
                pendingIntentUrl?.let { newTab(it, false); pendingIntentUrl = null }
                applyColors(); reinstallScripts()
            }.start()
        }, 300)
    }

    // ======================= Session =======================
    private val saver = Runnable { saveSession() }
    fun saveSessionSoon() { handler.removeCallbacks(saver); handler.postDelayed(saver, 800) }
    fun saveSession() {
        val list = tabs.filter { !it.isPrivate && !it.displayUrl.startsWith("nova://setup") && !it.displayUrl.startsWith("nova://warning") }
        val arr = JSONArray(); list.forEach { arr.put(JSONObject().put("url", it.displayUrl.ifEmpty { it.url }).put("title", it.title)) }
        Store.tabs.value = JSONObject().put("tabs", arr).put("active", maxOf(0, list.indexOf(current))); Store.tabs.saveNow()
    }
    fun restoreSession() {
        val s = Store.tabs.obj; val arr = s.optJSONArray("tabs") ?: JSONArray(); val active = s.optInt("active")
        if (Store.bool("restoreTabs") && !Store.bool("clearOnExit") && arr.length() > 0) {
            for (i in 0 until arr.length()) { val e = arr.getJSONObject(i); newTab(e.optString("url"), false, background = true, lazy = true, title = e.optString("title")) }
            tabs.sortBy { 0 }
            showTab(tabs[minOf(active, tabs.size - 1)])
        } else newTab(null, false, background = false)
    }

    // ======================= Téléchargements =======================
    fun download(t: Tab, url: String, ua: String, cd: String?, mime: String?) {
        if (!url.startsWith("http")) { toast("Téléchargement non pris en charge pour ce type de lien"); return }
        try {
            val name = URLUtil.guessFileName(url, cd, mime)
            val req = DownloadManager.Request(Uri.parse(url)).apply {
                setMimeType(mime); addRequestHeader("User-Agent", ua)
                CookieManager.getInstance().getCookie(url)?.let { if (!t.isPrivate) addRequestHeader("Cookie", it) }
                setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, name); setTitle(name)
            }
            val dm = getSystemService(DOWNLOAD_SERVICE) as DownloadManager
            val id = dm.enqueue(req)
            if (!t.isPrivate) {
                val rec = JSONObject().put("id", id).put("name", name).put("url", url).put("state", "progress").put("received", 0).put("total", 0).put("time", System.currentTimeMillis())
                val n = JSONArray().put(rec); val old = Store.downloads.arr; for (i in 0 until minOf(old.length(), 199)) n.put(old.get(i))
                Store.downloads.value = n; Store.downloads.save()
            }
            toast(L("ui.downloadStarted", "name" to name))
        } catch (e: Exception) { toast(L("downloads.failed") + " : " + e.message) }
    }
    fun downloadsList(): JSONArray {
        val dm = getSystemService(DOWNLOAD_SERVICE) as DownloadManager
        val arr = Store.downloads.arr
        for (i in 0 until arr.length()) {
            val r = arr.getJSONObject(i)
            if (r.optString("state") != "progress") continue
            dm.query(DownloadManager.Query().setFilterById(r.optLong("id"))).use { c ->
                if (c != null && c.moveToFirst()) {
                    val st = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
                    r.put("received", c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)))
                    r.put("total", c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)).coerceAtLeast(0))
                    r.put("state", when (st) { DownloadManager.STATUS_SUCCESSFUL -> "done"; DownloadManager.STATUS_FAILED -> "failed"; else -> "progress" })
                } else r.put("state", "cancelled")
            }
        }
        Store.downloads.save()
        return arr
    }
    fun downloadAction(id: Long, action: String) {
        val dm = getSystemService(DOWNLOAD_SERVICE) as DownloadManager
        when (action) {
            "open" -> dm.getUriForDownloadedFile(id)?.let { u -> try { startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(u, dm.getMimeTypeForDownloadedFile(id)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)) } catch (e: Exception) { toast(e.message ?: "") } }
            "show" -> try { startActivity(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)) } catch (_: Exception) {}
            "cancel" -> dm.remove(id)
            "remove" -> { val a = JSONArray(); val o = Store.downloads.arr; for (i in 0 until o.length()) if (o.getJSONObject(i).optLong("id") != id) a.put(o.get(i)); Store.downloads.value = a; Store.downloads.save() }
        }
    }

    // ======================= Plein écran, fichiers, autorisations =======================
    fun showFullscreen(v: View, cb: WebChromeClient.CustomViewCallback) {
        if (fullscreenView != null) { cb.onCustomViewHidden(); return }
        fullscreenView = v; fullscreenCb = cb
        root.addView(v, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        v.setBackgroundColor(Color.BLACK)
        WindowInsetsControllerCompat(window, window.decorView).apply { hide(WindowInsetsCompat.Type.systemBars()); systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE }
    }
    fun hideFullscreen() {
        fullscreenView?.let { root.removeView(it) }; fullscreenView = null
        fullscreenCb?.onCustomViewHidden(); fullscreenCb = null
        WindowInsetsControllerCompat(window, window.decorView).show(WindowInsetsCompat.Type.systemBars())
    }
    fun chooseFile(cb: ValueCallback<Array<Uri>>, p: WebChromeClient.FileChooserParams): Boolean {
        fileCb?.onReceiveValue(null); fileCb = cb
        return try { fileChooser.launch(p.createIntent()); true } catch (e: Exception) { fileCb = null; false }
    }
    private fun withPermissions(perms: Array<String>, then: (Boolean) -> Unit) {
        val missing = perms.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) then(true) else { pendingPermission = then; permLauncher.launch(missing.toTypedArray()) }
    }
    fun askPermission(t: Tab, r: PermissionRequest) {
        val wanted = r.resources.filter { it == PermissionRequest.RESOURCE_VIDEO_CAPTURE || it == PermissionRequest.RESOURCE_AUDIO_CAPTURE || it == PermissionRequest.RESOURCE_PROTECTED_MEDIA_ID }
        if (wanted.isEmpty()) { r.deny(); return }
        if (wanted.all { it == PermissionRequest.RESOURCE_PROTECTED_MEDIA_ID }) { r.grant(wanted.toTypedArray()); return }
        val label = wanted.joinToString(", ") { if (it == PermissionRequest.RESOURCE_VIDEO_CAPTURE) "caméra" else if (it == PermissionRequest.RESOURCE_AUDIO_CAPTURE) "micro" else "contenu protégé" }
        AlertDialog.Builder(this).setTitle(r.origin.host).setMessage("${r.origin.host} souhaite accéder à : $label")
            .setPositiveButton("Autoriser") { _, _ ->
                val perms = mutableListOf<String>()
                if (PermissionRequest.RESOURCE_VIDEO_CAPTURE in wanted) perms.add(Manifest.permission.CAMERA)
                if (PermissionRequest.RESOURCE_AUDIO_CAPTURE in wanted) perms.add(Manifest.permission.RECORD_AUDIO)
                withPermissions(perms.toTypedArray()) { ok -> if (ok) r.grant(wanted.toTypedArray()) else r.deny() }
            }.setNegativeButton("Refuser") { _, _ -> r.deny() }.setOnCancelListener { r.deny() }.show()
    }
    fun askGeolocation(origin: String, cb: GeolocationPermissions.Callback) {
        AlertDialog.Builder(this).setTitle(Uri.parse(origin).host).setMessage("${Uri.parse(origin).host} souhaite connaître votre position.")
            .setPositiveButton("Autoriser") { _, _ -> withPermissions(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)) { ok -> cb.invoke(origin, ok, false) } }
            .setNegativeButton("Refuser") { _, _ -> cb.invoke(origin, false, false) }.show()
    }
    fun openExternal(u: Uri) {
        try { startActivity(Intent(Intent.ACTION_VIEW, u).addCategory(Intent.CATEGORY_BROWSABLE)) } catch (_: Exception) {
            if (u.scheme == "intent") try { val i = Intent.parseUri(u.toString(), Intent.URI_INTENT_SCHEME); i.getStringExtra("browser_fallback_url")?.let { current?.load(it) } } catch (_: Exception) {}
        }
    }
}
