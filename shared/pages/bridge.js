/* NOVA Browser — pont entre les pages internes (nova://…) et l'application native.
 * Transports : Electron (window.__novaNative), macOS WKWebView (webkit.messageHandlers.nova,
 * avec réponse), Android WebView (objet novaBridge de addWebMessageListener).
 * Sans application native (ouverture dans un navigateur classique), un mode démo basé sur
 * localStorage permet de prévisualiser les pages. */
(function () {
  'use strict';
  var listeners = {};
  var pending = {};
  var seq = 0;
  var transport;

  function parse(r) { if (typeof r === 'string') { try { return JSON.parse(r); } catch (e) { return r; } } return r; }

  if (window.__novaNative) {
    transport = function (m, a) { return window.__novaNative.invoke(m, JSON.stringify(a == null ? null : a)).then(parse); };
    window.__novaNative.onEvent(function (name, data) { emit(name, parse(data)); });
  } else if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.nova) {
    transport = function (m, a) {
      return window.webkit.messageHandlers.nova.postMessage({ method: m, args: JSON.stringify(a == null ? null : a) }).then(parse);
    };
  } else if (window.novaBridge) {
    window.novaBridge.onmessage = function (e) {
      var msg = parse(e.data);
      if (msg && msg.id && pending[msg.id]) {
        var p = pending[msg.id]; delete pending[msg.id];
        if (msg.error) p.rej(new Error(msg.error)); else p.res(msg.result);
      } else if (msg && msg.event) emit(msg.event, msg.data);
    };
    transport = function (m, a) {
      return new Promise(function (res, rej) {
        var id = ++seq; pending[id] = { res: res, rej: rej };
        window.novaBridge.postMessage(JSON.stringify({ id: id, method: m, args: a == null ? null : a }));
      });
    };
  } else {
    transport = demoTransport();
  }

  function emit(name, data) { (listeners[name] || []).forEach(function (cb) { try { cb(data); } catch (e) { console.error(e); } }); }

  var Nova = {
    state: null,
    call: function (method, args) { return transport(method, args); },
    on: function (name, cb) { (listeners[name] = listeners[name] || []).push(cb); },
    _emit: function (name, data) { emit(name, parse(data)); },
    t: function (key, vars) {
      var s = (Nova.state && Nova.state.strings && Nova.state.strings[key]) || key;
      if (vars) Object.keys(vars).forEach(function (k) { s = s.split('{' + k + '}').join(vars[k]); });
      return s;
    },
    route: function () {
      var params = new URLSearchParams(location.search);
      var name = location.protocol === 'nova:' ? location.host : (params.get('view') || location.pathname.split('/').pop().replace('.html', ''));
      return { name: name, params: params };
    },
    applyTheme: function (theme) {
      var root = document.documentElement;
      if (theme === 'light' || theme === 'dark') root.setAttribute('data-theme', theme);
      else root.removeAttribute('data-theme');
    },
    applyI18n: function (rootEl) {
      (rootEl || document).querySelectorAll('[data-i18n]').forEach(function (el) { el.textContent = Nova.t(el.getAttribute('data-i18n')); });
      (rootEl || document).querySelectorAll('[data-i18n-ph]').forEach(function (el) { el.setAttribute('placeholder', Nova.t(el.getAttribute('data-i18n-ph'))); });
      (rootEl || document).querySelectorAll('[data-i18n-title]').forEach(function (el) { el.setAttribute('title', Nova.t(el.getAttribute('data-i18n-title'))); el.setAttribute('aria-label', Nova.t(el.getAttribute('data-i18n-title'))); });
      if (Nova.state && Nova.state.settings) document.documentElement.lang = Nova.state.settings.language || 'fr';
    },
    ready: function () {
      return Nova.call('getState').then(function (st) {
        Nova.state = st;
        Nova.applyTheme(st.settings.theme);
        Nova.applyI18n();
        document.documentElement.classList.add('platform-' + st.platform);
        return st;
      });
    },
    searchUrl: function (engine, q) {
      var e = { google: 'https://www.google.com/search?q=', bing: 'https://www.bing.com/search?q=',
        duckduckgo: 'https://duckduckgo.com/?q=', ecosia: 'https://www.ecosia.org/search?q=' };
      return (e[engine] || e.google) + encodeURIComponent(q);
    },
    toUrl: function (input, engine) {
      var s = (input || '').trim();
      if (!s) return null;
      if (/^[a-z][a-z0-9+.-]*:\/\//i.test(s) || /^(about|nova|data|mailto|tel):/i.test(s)) return s;
      if (!/\s/.test(s) && (/^localhost(:\d+)?(\/|$)/i.test(s) || /^\d{1,3}(\.\d{1,3}){3}(:\d+)?(\/|$)/.test(s) || /^[^\s\/]+\.[a-z]{2,}(:\d+)?(\/.*)?$/i.test(s)))
        return 'https://' + s;
      return Nova.searchUrl(engine, s);
    },
    esc: function (s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); },
    host: function (u) { try { return new URL(u).hostname.replace(/^www\./, ''); } catch (e) { return u; } },
    favicon: function (u, title) {
      var h = Nova.host(u);
      var letter = (title || h || '?').trim().charAt(0).toUpperCase();
      var hue = 0; for (var i = 0; i < h.length; i++) hue = (hue * 31 + h.charCodeAt(i)) % 360;
      return '<span class="fav" style="--h:' + hue + '">' + Nova.esc(letter) + '</span>';
    }
  };
  Nova.on('settings', function (s) {
    if (!Nova.state) return;
    var langChanged = s.language !== Nova.state.settings.language;
    Nova.state.settings = s;
    Nova.applyTheme(s.theme);
    if (langChanged) Nova.call('getState').then(function (st) { Nova.state = st; Nova.applyI18n(); emit('i18n', st); });
  });
  window.Nova = Nova;

  /* ---------- Mode démo (aperçu hors application) ---------- */
  function demoTransport() {
    var KEY = 'nova-demo';
    var db = JSON.parse(localStorage.getItem(KEY) || 'null') || {
      settings: { setupDone: false, language: 'fr', theme: 'auto', searchEngine: 'google', adblock: true, trackers: true,
        popups: true, safeBrowsing: true, youtube: true, cookies: 'block-third-party', doNotTrack: true, clearOnExit: false,
        showClock: true, background: 'aurora', customBackground: '', restoreTabs: true },
      bookmarks: [{ id: 1, title: 'Wikipédia', url: 'https://fr.wikipedia.org' }, { id: 2, title: 'YouTube', url: 'https://www.youtube.com' }],
      history: [], downloads: [], allow: [], stats: { ads: 0, trackers: 0, youtube: 0, popups: 0 }
    };
    var strings = {};
    function save() { localStorage.setItem(KEY, JSON.stringify(db)); }
    function loadStrings(lang) {
      return fetch('../i18n/' + lang + '.json').then(function (r) { return r.json(); }).catch(function () { return {}; }).then(function (s) { strings = s; });
    }
    var api = {
      getState: function () {
        return loadStrings(db.settings.language).then(function () {
          return { platform: 'demo', version: '1.0.0', engine: 'Aperçu', settings: db.settings, strings: strings,
            languages: [{ code: 'fr', name: 'Français' }, { code: 'en', name: 'English' }], stats: db.stats,
            favorites: db.bookmarks, recent: db.history.slice(0, 8), filters: { generated: new Date().toISOString(), rules: 0 }, dataPath: 'localStorage' };
        });
      },
      setSettings: function (p) { Object.assign(db.settings, p); save(); setTimeout(function () { emit('settings', db.settings); }); return db.settings; },
      completeSetup: function (p) { Object.assign(db.settings, p, { setupDone: true }); save(); location.href = 'newtab.html'; return db.settings; },
      getHistory: function () { return db.history; }, clearHistory: function () { db.history = []; save(); return true; },
      deleteHistory: function (a) { db.history = db.history.filter(function (h) { return h.id !== a.id; }); save(); return true; },
      getBookmarks: function () { return db.bookmarks; },
      addBookmark: function (a) { db.bookmarks.push({ id: Date.now(), title: a.title, url: a.url }); save(); return db.bookmarks; },
      removeBookmark: function (a) { db.bookmarks = db.bookmarks.filter(function (b) { return b.id !== a.id; }); save(); return db.bookmarks; },
      updateBookmark: function (a) { db.bookmarks.forEach(function (b) { if (b.id === a.id) { b.title = a.title; b.url = a.url; } }); save(); return db.bookmarks; },
      getDownloads: function () { return db.downloads; }, clearDownloads: function () { db.downloads = []; save(); return true; },
      downloadAction: function () { return true; },
      getStats: function () { return db.stats; }, resetStats: function () { db.stats = { ads: 0, trackers: 0, youtube: 0, popups: 0 }; save(); return db.stats; },
      updateFilters: function () { return { ok: true, filters: { generated: new Date().toISOString(), rules: 0 } }; },
      getAllowlist: function () { return db.allow; }, setAllowed: function (a) { db.allow = db.allow.filter(function (h) { return h !== a.host; }); if (a.allowed) db.allow.push(a.host); save(); return db.allow; },
      clearData: function () { return true; }, restartSetup: function () { location.href = 'setup.html'; return true; },
      openUrl: function (a) { location.href = a.url; return true; }, setBackground: function (a) { db.settings.customBackground = a.data; db.settings.background = 'custom'; save(); return db.settings; }
    };
    return function (m, a) { return Promise.resolve(api[m] ? api[m](a || {}) : null); };
  }
})();
