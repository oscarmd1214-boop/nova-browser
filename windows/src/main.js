'use strict';
// NOVA Browser — processus principal (Windows portable ; fonctionne aussi sur macOS pour les tests).
const { app, BaseWindow, WebContentsView, ipcMain, session, protocol, nativeTheme, Menu, clipboard, shell, dialog, net } = require('electron');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { JsonStore, DEFAULT_SETTINGS, DEFAULT_BOOKMARKS } = require('./store');
const { NovaBlocker, hostOf } = require('./blocker');

const IS_MAC = process.platform === 'darwin';
const ROOT = path.join(__dirname, '..');
const SHARED = path.join(ROOT, 'shared');
const PAGES = path.join(SHARED, 'pages');
const ASSETS = path.join(ROOT, 'assets');
const VERSION = require('../package.json').version;

// ---------- Données portables ----------
function resolveDataDir() {
  if (process.env.NOVA_DATA_DIR) return process.env.NOVA_DATA_DIR;
  if (app.isPackaged && process.platform === 'win32') {
    const portable = path.join(path.dirname(process.execPath), 'NOVA Data');
    try {
      fs.mkdirSync(portable, { recursive: true });
      const t = path.join(portable, '.ecriture');
      fs.writeFileSync(t, 'ok'); fs.unlinkSync(t);
      return portable;
    } catch (e) { /* support en lecture seule : repli sur le profil Windows */ }
  }
  return path.join(app.getPath('appData'), 'NOVA Browser');
}
const DATA = resolveDataDir();
fs.mkdirSync(DATA, { recursive: true });
app.setPath('userData', DATA);
app.setPath('sessionData', path.join(DATA, 'Session'));
try { app.setPath('crashDumps', path.join(DATA, 'Crashpad')); } catch (e) {}
// Le cache disque va dans le dossier temporaire : la clé USB s'use moins et reste rapide.
app.commandLine.appendSwitch('disk-cache-dir', path.join(os.tmpdir(), 'NOVA Browser Cache'));
app.setName('NOVA Browser');
if (process.platform === 'win32') app.setAppUserModelId('NOVA.Browser');

protocol.registerSchemesAsPrivileged([{ scheme: 'nova', privileges: { standard: true, secure: true, supportFetchAPI: true } }]);

if (!app.requestSingleInstanceLock()) { app.quit(); }
// Les scriptlets de filtrage peuvent échouer sur certaines pages : sans conséquence, on journalise seulement.
process.on('unhandledRejection', (e) => { if (process.env.NOVA_DEBUG) console.warn('[rejet]', e && e.message); });

// ---------- Stockage ----------
const settings = new JsonStore(DATA, 'settings', DEFAULT_SETTINGS);
const bookmarks = new JsonStore(DATA, 'bookmarks', DEFAULT_BOOKMARKS);
const history = new JsonStore(DATA, 'history', []);
const sessionStore = new JsonStore(DATA, 'tabs', { tabs: [], active: 0 });
const downloadsStore = new JsonStore(DATA, 'downloads', []);
const stats = new JsonStore(DATA, 'stats', { ads: 0, trackers: 0, youtube: 0, popups: 0 });
const allowlist = new JsonStore(DATA, 'allowlist', []);
const S = () => settings.data;

// ---------- Traductions ----------
const I18N = path.join(SHARED, 'i18n');
const languages = JSON.parse(fs.readFileSync(path.join(I18N, 'languages.json'), 'utf8'));
let strings = {};
function loadStrings() {
  const base = JSON.parse(fs.readFileSync(path.join(I18N, 'fr.json'), 'utf8'));
  let cur = {};
  try { cur = JSON.parse(fs.readFileSync(path.join(I18N, (S().language || 'fr').replace(/[^a-z-]/gi, '') + '.json'), 'utf8')); } catch (e) {}
  strings = Object.assign(base, cur);
}
function t(key, vars) { let s = strings[key] || key; if (vars) for (const k of Object.keys(vars)) s = s.split('{' + k + '}').join(vars[k]); return s; }
loadStrings();

// ---------- État ----------
let win = null, ui = null, setupView = null;
const tabs = [];
let activeId = null, nextTabId = 1;
let overview = false, chromeHeight = 96, fullscreenTab = null;
const closedTabs = [];
const dlItems = new Map();
let privateSession = null, defaultSession = null;

const blocker = new NovaBlocker({
  assetsDir: ASSETS, sharedDir: SHARED, dataDir: DATA,
  getSettings: S,
  isAllowlisted: (h) => !!h && allowlist.data.includes(h.replace(/^www\./, '')),
  pageUrlFor: (wc) => { const tb = tabByWC(wc); return tb ? tb.url : (wc && !wc.isDestroyed() ? wc.getURL() : ''); },
  onBlocked: (kind, wc) => countBlocked(kind, wc),
  onDangerous: (wc, url) => { const tb = tabByWC(wc); if (tb) setImmediate(() => tb.view.webContents.loadURL('nova://warning/?url=' + encodeURIComponent(url))); }
});

function tabByWC(wc) { if (!wc) return null; return tabs.find(x => !x.view.webContents.isDestroyed() && x.view.webContents.id === wc.id) || null; }
function tabById(id) { return tabs.find(x => x.id === id) || null; }
function activeTab() { return tabById(activeId); }

let statsTimer = null;
function countBlocked(kind, wc) {
  const tb = tabByWC(wc);
  if (tb) { tb.blocked++; if (kind === 'youtube') tb.yt++; }
  if (!(tb && tb.private)) { stats.data[kind] = (stats.data[kind] || 0) + 1; stats.save(); }
  if (!statsTimer) statsTimer = setTimeout(() => { statsTimer = null; pushTabs(); broadcast('stats', stats.data); }, 400);
}

// ---------- Protocole nova:// ----------
const PAGE_MAP = { newtab: 'newtab.html', private: 'newtab.html', settings: 'settings.html', history: 'library.html', bookmarks: 'library.html',
  downloads: 'library.html', setup: 'setup.html', warning: 'warning.html' };
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.svg': 'image/svg+xml',
  '.png': 'image/png', '.json': 'application/json' };
function setupProtocol(sess) {
  sess.protocol.handle('nova', async (req) => {
    const u = new URL(req.url);
    let file = (u.pathname === '/' || u.pathname === '') ? PAGE_MAP[u.hostname] : path.basename(u.pathname);
    if (!file) return new Response('Introuvable', { status: 404 });
    const full = path.join(PAGES, file);
    if (!full.startsWith(PAGES)) return new Response('Interdit', { status: 403 });
    try {
      const body = await fs.promises.readFile(full);
      return new Response(body, { headers: { 'content-type': MIME[path.extname(file)] || 'application/octet-stream',
        'content-security-policy': "default-src 'self' nova:; script-src 'self' nova: 'unsafe-inline'; style-src 'self' nova: 'unsafe-inline'; img-src * data: blob:; connect-src 'self' nova:" } });
    } catch (e) { return new Response('Introuvable', { status: 404 }); }
  });
}

// ---------- Fenêtre et mise en page ----------
const COLORS = { light: { bg: '#F4F4F8', sym: '#1C1C1E' }, dark: { bg: '#1C1C1F', sym: '#F5F5F7' } };
function themeColors() { return nativeTheme.shouldUseDarkColors ? COLORS.dark : COLORS.light; }

function createWindow() {
  const bounds = S().windowBounds || { width: 1280, height: 820 };
  win = new BaseWindow({
    width: bounds.width, height: bounds.height, x: bounds.x, y: bounds.y, minWidth: 520, minHeight: 400,
    title: 'NOVA Browser', backgroundColor: themeColors().bg, show: false,
    icon: path.join(SHARED, 'brand', 'png', 'nova-256.png'),
    titleBarStyle: 'hidden',
    ...(IS_MAC ? { trafficLightPosition: { x: 14, y: 13 } } : { titleBarOverlay: { color: themeColors().bg, symbolColor: themeColors().sym, height: 40 } })
  });
  if (S().windowMaximized) win.maximize();
  ui = new WebContentsView({ webPreferences: { preload: path.join(__dirname, 'preload', 'ui.js'), sandbox: true, contextIsolation: true, session: uiSession() } });
  ui.setBackgroundColor('#00000000');
  win.contentView.addChildView(ui);
  ui.webContents.loadFile(path.join(__dirname, 'ui', 'index.html'));
  ui.webContents.on('before-input-event', (e, input) => { if (handleShortcut(input)) e.preventDefault(); });
  ui.webContents.once('did-finish-load', () => { win.show(); });
  win.on('resize', layout);
  win.on('close', () => {
    if (!win.isMaximized() && !win.isFullScreen()) S().windowBounds = win.getBounds();
    S().windowMaximized = win.isMaximized(); settings.saveNow();
    saveSession(true);
  });
  win.on('closed', () => { win = null; app.quit(); });
  nativeTheme.on('updated', () => { if (win && !IS_MAC) win.setTitleBarOverlay({ color: themeColors().bg, symbolColor: themeColors().sym }); broadcast('theme', nativeTheme.shouldUseDarkColors); });

  if (!S().setupDone) showSetup(); else restoreSession();
  layout();
}

let _uiSession = null;
function uiSession() {
  if (!_uiSession) { _uiSession = session.fromPartition('nova-ui'); setupProtocol(_uiSession); }
  return _uiSession;
}

function layout() {
  if (!win) return;
  const [w, h] = win.getContentSize();
  const tb = activeTab();
  if (fullscreenTab && tb === fullscreenTab) { tb.view.setBounds({ x: 0, y: 0, width: w, height: h }); return; }
  ui.setBounds({ x: 0, y: 0, width: w, height: overview ? h : chromeHeight });
  if (tb && !overview) tb.view.setBounds({ x: 0, y: chromeHeight, width: w, height: Math.max(0, h - chromeHeight) });
  if (setupView) setupView.setBounds({ x: 0, y: 0, width: w, height: h });
}

function showSetup() {
  if (setupView) return;
  setupView = new WebContentsView({ webPreferences: { preload: path.join(__dirname, 'preload', 'ui.js'), sandbox: true, contextIsolation: true, session: uiSession() } });
  setupView.setBackgroundColor(themeColors().bg);
  win.contentView.addChildView(setupView);
  setupView.webContents.loadURL('nova://setup/');
  setupView.webContents.on('will-navigate', (e) => e.preventDefault());
  layout();
}
function closeSetup() {
  if (!setupView) return;
  const v = setupView; setupView = null;
  win.contentView.removeChildView(v);
  v.webContents.close();
  if (tabs.length === 0) restoreSession();
  layout(); pushTabs();
}

// ---------- Onglets ----------
function newTab(url, opts = {}) {
  const priv = !!opts.private;
  const sess = priv ? getPrivateSession() : defaultSession;
  const view = new WebContentsView({ webPreferences: { session: sess, preload: path.join(__dirname, 'preload', 'tab.js'), sandbox: true, contextIsolation: true,
    spellcheck: true, scrollBounce: true, safeDialogs: true } });
  view.setBackgroundColor(themeColors().bg);
  const tab = { id: nextTabId++, view, private: priv, url: url || (priv ? 'nova://private/' : 'nova://newtab/'), title: opts.title || '', loading: false,
    blocked: 0, yt: 0, favicon: '', thumb: null, pending: !!opts.lazy, zoom: 1 };
  wireTab(tab);
  const idx = opts.index != null ? opts.index : (opts.afterActive && activeTab() ? tabs.indexOf(activeTab()) + 1 : tabs.length);
  tabs.splice(idx, 0, tab);
  if (!tab.pending) view.webContents.loadURL(tab.url);
  if (!opts.background) activate(tab.id); else pushTabs();
  saveSession();
  return tab;
}

function wireTab(tab) {
  const wc = tab.view.webContents;
  const update = () => pushTabs();
  wc.on('did-start-loading', () => { tab.loading = true; update(); });
  wc.on('did-stop-loading', () => { tab.loading = false; update(); saveSession(); });
  wc.on('page-title-updated', (_e, title) => { tab.title = title; update(); if (!tab.private) updateHistoryTitle(tab.url, title); saveSession(); });
  wc.on('page-favicon-updated', (_e, favs) => { tab.favicon = (favs && favs[0]) || ''; update(); });
  wc.on('did-start-navigation', (d) => { if (d.isMainFrame && !d.isSameDocument) { tab.blocked = 0; tab.yt = 0; tab.favicon = ''; } });
  wc.on('did-navigate', (_e, url) => { tab.url = url; tab.title = wc.getTitle(); if (!tab.private) addHistory(url, tab.title); update(); saveSession(); });
  wc.on('did-navigate-in-page', (_e, url, isMain) => { if (isMain) { tab.url = url; update(); saveSession(); } });
  wc.on('will-navigate', (e, url) => { if (url.startsWith('nova:') && !tab.url.startsWith('nova:')) e.preventDefault(); });
  wc.on('will-frame-navigate', (d) => { if (!d.isMainFrame && d.url.startsWith('nova:')) d.preventDefault(); });
  wc.on('found-in-page', (_e, r) => sendUI('find', { active: r.activeMatchOrdinal, total: r.matches }));
  wc.on('enter-html-full-screen', () => { fullscreenTab = tab; win.setFullScreen(true); layout(); });
  wc.on('leave-html-full-screen', () => { fullscreenTab = null; win.setFullScreen(false); layout(); });
  wc.on('before-input-event', (e, input) => { if (handleShortcut(input)) e.preventDefault(); });
  wc.on('context-menu', (_e, p) => contextMenu(tab, p));
  wc.on('render-process-gone', (_e, d) => { if (d.reason !== 'clean-exit') { tab.loading = false; update(); } });
  wc.on('zoom-changed', (_e, dir) => zoom(dir === 'in' ? 1 : -1));
  wc.setWindowOpenHandler(({ url, disposition }) => {
    if (S().popups && S().adblock && blocker.engine && !blocker.isAllowlisted(hostOf(tab.url))) {
      try {
        const { Request } = require('@ghostery/adblocker-electron');
        const r = blocker.engine.match(Request.fromRawDetails({ url, sourceUrl: tab.url, type: 'popup' }));
        if (r.match) { countBlocked('popups', wc); sendUI('toast', t('ui.popupBlocked')); return { action: 'deny' }; }
      } catch (e) {}
    }
    if (/^(https?|nova):/i.test(url) || url === 'about:blank') {
      if (url.startsWith('nova:') && !tab.url.startsWith('nova:')) return { action: 'deny' };
      newTab(url, { private: tab.private, background: disposition === 'background-tab', afterActive: true });
    }
    return { action: 'deny' };
  });
}

function activate(id) {
  const tab = tabById(id); if (!tab) return;
  const prev = activeTab();
  if (prev && prev !== tab) {
    captureThumb(prev);
    try { win.contentView.removeChildView(prev.view); } catch (e) {}
  }
  activeId = id;
  if (tab.pending) { tab.pending = false; tab.view.webContents.loadURL(tab.url); }
  if (!overview) {
    win.contentView.addChildView(tab.view);
    if (setupView) { win.contentView.removeChildView(setupView); win.contentView.addChildView(setupView); }
  }
  layout(); pushTabs(); saveSession();
  if (!overview && !tab.url.startsWith('nova://newtab') && !tab.url.startsWith('nova://private')) tab.view.webContents.focus();
  else sendUI('focusAddress');
}

function closeTab(id) {
  const tab = tabById(id); if (!tab) return;
  const i = tabs.indexOf(tab);
  if (!tab.private) closedTabs.push({ url: tab.url, title: tab.title });
  tabs.splice(i, 1);
  try { win.contentView.removeChildView(tab.view); } catch (e) {}
  tab.view.webContents.close();
  if (tab.private && !tabs.some(x => x.private)) clearPrivateSession();
  if (tabs.length === 0) { if (!overview) newTab(); else { activeId = null; pushTabs(); } }
  else if (activeId === id) activate(tabs[Math.min(i, tabs.length - 1)].id);
  else pushTabs();
  saveSession();
}

async function captureThumb(tab) {
  try {
    if (tab.view.webContents.isDestroyed() || tab.pending) return;
    const img = await tab.view.webContents.capturePage();
    if (!img.isEmpty()) tab.thumb = img.resize({ width: 480 }).toDataURL();
  } catch (e) {}
}

function displayUrl(u) { if (!u || u.startsWith('nova://newtab') || u.startsWith('nova://private')) return ''; return u; }
function pushTabs() {
  if (!ui || ui.webContents.isDestroyed()) return;
  const tb = activeTab();
  const wc = tb && !tb.view.webContents.isDestroyed() ? tb.view.webContents : null;
  const host = tb ? hostOf(tb.url).replace(/^www\./, '') : '';
  sendUI('tabs', {
    activeId,
    tabs: tabs.map(x => ({ id: x.id, title: x.title || (x.url.startsWith('nova://private') ? t('ui.newPrivateTab') : x.url.startsWith('nova://newtab') ? t('ui.newTab') : x.url), url: displayUrl(x.url),
      loading: x.loading, private: x.private, favicon: x.favicon, blocked: x.blocked, yt: x.yt })),
    canBack: wc ? wc.navigationHistory.canGoBack() : false,
    canForward: wc ? wc.navigationHistory.canGoForward() : false,
    host, allowed: !!host && allowlist.data.includes(host), secure: tb ? tb.url.startsWith('https:') : false,
    internal: tb ? tb.url.startsWith('nova:') : true,
    bookmarked: tb ? bookmarks.data.some(b => b.url === tb.url) : false,
    downloadsActive: [...dlItems.values()].filter(d => d.getState() === 'progressing').length,
    zoom: tb ? Math.round(tb.zoom * 100) : 100
  });
}
function sendUI(name, data) { if (ui && !ui.webContents.isDestroyed()) ui.webContents.send('nova:event', name, JSON.stringify(data)); }
function broadcast(name, data) {
  const payload = JSON.stringify(data);
  for (const x of tabs) if (!x.view.webContents.isDestroyed() && x.url.startsWith('nova:')) x.view.webContents.send('nova:event', name, payload);
  if (setupView) setupView.webContents.send('nova:event', name, payload);
  sendUI(name, data);
}

// ---------- Navigation ----------
const ENGINES = { google: 'https://www.google.com/search?q=', bing: 'https://www.bing.com/search?q=', duckduckgo: 'https://duckduckgo.com/?q=', ecosia: 'https://www.ecosia.org/search?q=' };
function toUrl(input) {
  const s = String(input || '').trim();
  if (!s) return null;
  if (/^[a-z][a-z0-9+.-]*:\/\//i.test(s) || /^(about|nova|data|mailto):/i.test(s)) return s;
  if (!/\s/.test(s) && (/^localhost(:\d+)?(\/|$)/i.test(s) || /^\d{1,3}(\.\d{1,3}){3}(:\d+)?(\/|$)/.test(s) || /^[^\s/]+\.[a-z]{2,}(:\d+)?(\/.*)?$/i.test(s))) return 'https://' + s;
  return (ENGINES[S().searchEngine] || ENGINES.google) + encodeURIComponent(s);
}
function navigate(input, opts = {}) {
  const url = toUrl(input); if (!url) return;
  if (/^(javascript|file):/i.test(url)) return;
  const tb = activeTab();
  if (!tb || opts.newTab) return newTab(url, { private: opts.private != null ? opts.private : (tb && tb.private) });
  tb.url = url; tb.pending = false;
  tb.view.webContents.loadURL(url);
  tb.view.webContents.focus();
}
function openInternal(page) {
  const url = 'nova://' + page + '/';
  const existing = tabs.find(x => x.url.startsWith(url));
  if (existing) { activate(existing.id); return; }
  const tb = activeTab();
  if (tb && (tb.url.startsWith('nova://newtab') || tb.url === 'about:blank') && !tb.private) { tb.url = url; tb.view.webContents.loadURL(url); return; }
  newTab(url);
}
function zoom(dir) {
  const tb = activeTab(); if (!tb) return;
  const steps = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3];
  let i = steps.findIndex(z => Math.abs(z - tb.zoom) < 0.01); if (i < 0) i = 5;
  tb.zoom = dir === 0 ? 1 : steps[Math.max(0, Math.min(steps.length - 1, i + dir))];
  tb.view.webContents.setZoomFactor(tb.zoom); pushTabs();
}

// ---------- Historique, favoris, session ----------
let hid = Date.now();
function addHistory(url, title) {
  if (!/^https?:/i.test(url)) return;
  const h = history.data;
  if (h.length && h[0].url === url && Date.now() - h[0].time < 60000) { h[0].time = Date.now(); history.save(); return; }
  h.unshift({ id: ++hid, url, title: title || '', time: Date.now() });
  if (h.length > 5000) h.length = 5000;
  history.save();
}
function updateHistoryTitle(url, title) { const e = history.data.find(x => x.url === url); if (e && title) { e.title = title; history.save(); } }
function recent() {
  const seen = new Set(), out = [];
  for (const h of history.data) { const k = hostOf(h.url); if (seen.has(k)) continue; seen.add(k); out.push(h); if (out.length >= 8) break; }
  return out;
}
let sessionTimer = null;
function saveSession(now) {
  const run = () => {
    sessionStore.data = { tabs: tabs.filter(x => !x.private && !x.url.startsWith('nova://setup') && !x.url.startsWith('nova://warning')).map(x => ({ url: x.url, title: x.title })),
      active: Math.max(0, tabs.filter(x => !x.private).indexOf(activeTab())) };
    sessionStore.saveNow();
  };
  clearTimeout(sessionTimer);
  if (now) run(); else sessionTimer = setTimeout(run, 800);
}
function restoreSession() {
  const saved = sessionStore.data;
  if (S().restoreTabs && saved && saved.tabs && saved.tabs.length && !S().clearOnExit) {
    saved.tabs.forEach((x, i) => newTab(x.url, { title: x.title, background: true, lazy: i !== saved.active }));
    activate(tabs[Math.min(saved.active, tabs.length - 1)].id);
  } else newTab();
}

// ---------- Session privée ----------
function getPrivateSession() {
  if (!privateSession) {
    privateSession = session.fromPartition('nova-private-' + Date.now());
    privateSession.setUserAgent(userAgent());
    setupProtocol(privateSession);
    blocker.attach(privateSession);
    privateSession.on('will-download', onDownload);
    privateSession.setPermissionRequestHandler(permissionHandler);
  }
  return privateSession;
}
function clearPrivateSession() {
  if (!privateSession) return;
  const s = privateSession; privateSession = null;
  s.clearStorageData().catch(() => {}); s.clearCache().catch(() => {});
}

// ---------- Téléchargements ----------
function uniquePath(dir, name) {
  name = (name || 'telechargement').replace(/[\\/:*?"<>|]/g, '_');
  let p = path.join(dir, name), i = 1;
  const ext = path.extname(name), base = path.basename(name, ext);
  while (fs.existsSync(p)) p = path.join(dir, `${base} (${i++})${ext}`);
  return p;
}
function onDownload(_e, item, wc) {
  const p = uniquePath(app.getPath('downloads'), item.getFilename());
  item.setSavePath(p);
  const tb = tabByWC(wc);
  const rec = { id: Date.now() + Math.floor(Math.random() * 1000), name: path.basename(p), path: p, url: item.getURL(), state: 'progress', received: 0, total: item.getTotalBytes(), time: Date.now(), private: !!(tb && tb.private) };
  dlItems.set(rec.id, item);
  downloadsStore.data.unshift(rec); if (downloadsStore.data.length > 200) downloadsStore.data.length = 200;
  sendUI('toast', t('ui.downloadStarted', { name: rec.name }));
  let last = 0;
  item.on('updated', () => {
    rec.received = item.getReceivedBytes(); rec.total = item.getTotalBytes();
    if (Date.now() - last > 500) { last = Date.now(); broadcast('downloads', null); pushTabs(); }
  });
  item.once('done', (_ev, state) => {
    rec.state = state === 'completed' ? 'done' : state === 'cancelled' ? 'cancelled' : 'failed';
    rec.received = item.getReceivedBytes();
    if (rec.state === 'done') sendUI('toast', t('ui.downloadFinished', { name: rec.name }));
    if (!rec.private) downloadsStore.save();
    broadcast('downloads', null); pushTabs();
  });
  if (!rec.private) downloadsStore.save();
  pushTabs();
}

// ---------- Permissions (caméra, micro, notifications…) ----------
function permissionHandler(wc, permission, callback, details) {
  const safe = ['fullscreen', 'clipboard-sanitized-write', 'pointerLock', 'window-management'];
  if (safe.includes(permission)) return callback(true);
  if (!win) return callback(false);
  const host = hostOf(details.requestingUrl || wc.getURL());
  const labels = { media: details.mediaTypes && details.mediaTypes.includes('video') ? 'caméra / micro' : 'micro', geolocation: 'position', notifications: 'notifications', 'clipboard-read': 'presse-papiers' };
  if (!labels[permission]) return callback(false);
  dialog.showMessageBox(win, { type: 'question', buttons: [S().language === 'en' ? 'Allow' : 'Autoriser', S().language === 'en' ? 'Deny' : 'Refuser'], defaultId: 1, cancelId: 1,
    message: (S().language === 'en' ? `${host} wants to access: ` : `${host} souhaite accéder à : `) + labels[permission] }).then(r => callback(r.response === 0));
}

// ---------- Menus ----------
function contextMenu(tab, p) {
  const wc = tab.view.webContents;
  const items = [];
  if (p.linkURL) {
    items.push({ label: t('ctx.openLinkNewTab'), click: () => newTab(p.linkURL, { background: true, afterActive: true, private: tab.private }) });
    if (!tab.private) items.push({ label: t('ctx.openLinkPrivate'), click: () => newTab(p.linkURL, { private: true }) });
    items.push({ label: t('ctx.copyLink'), click: () => clipboard.writeText(p.linkURL) });
    items.push({ label: t('ctx.saveLink'), click: () => wc.downloadURL(p.linkURL) });
    items.push({ type: 'separator' });
  }
  if (p.mediaType === 'image' && p.srcURL) {
    items.push({ label: t('ctx.openImage'), click: () => newTab(p.srcURL, { background: true, afterActive: true, private: tab.private }) });
    items.push({ label: t('ctx.saveImage'), click: () => wc.downloadURL(p.srcURL) });
    items.push({ label: t('ctx.copyImage'), click: () => wc.copyImageAt(p.x, p.y) });
    items.push({ type: 'separator' });
  }
  if (p.isEditable) {
    for (const s of (p.dictionarySuggestions || []).slice(0, 4)) items.push({ label: s, click: () => wc.replaceMisspelling(s) });
    if (p.dictionarySuggestions && p.dictionarySuggestions.length) items.push({ type: 'separator' });
    items.push({ label: t('ctx.cut'), role: 'cut', enabled: p.editFlags.canCut }, { label: t('ctx.copy'), role: 'copy', enabled: p.editFlags.canCopy },
      { label: t('ctx.paste'), role: 'paste', enabled: p.editFlags.canPaste }, { label: t('ctx.selectAll'), role: 'selectAll' }, { type: 'separator' });
  } else if (p.selectionText) {
    const q = p.selectionText.trim().slice(0, 40);
    items.push({ label: t('ctx.copy'), role: 'copy' }, { label: t('ctx.searchFor', { q }), click: () => newTab((ENGINES[S().searchEngine] || ENGINES.google) + encodeURIComponent(p.selectionText.trim().slice(0, 300)), { afterActive: true, private: tab.private }) }, { type: 'separator' });
  }
  items.push({ label: t('ui.back'), enabled: wc.navigationHistory.canGoBack(), click: () => wc.navigationHistory.goBack() },
    { label: t('ui.forward'), enabled: wc.navigationHistory.canGoForward(), click: () => wc.navigationHistory.goForward() },
    { label: t('ui.reload'), click: () => wc.reload() }, { type: 'separator' },
    { label: t('ctx.inspect'), click: () => wc.inspectElement(p.x, p.y) });
  Menu.buildFromTemplate(items).popup({ window: win });
}
function mainMenu(x, y) {
  const tb = activeTab();
  const items = [
    { label: t('ui.newTab'), accelerator: 'CmdOrCtrl+T', click: () => newTab() },
    { label: t('ui.newPrivateTab'), accelerator: 'CmdOrCtrl+Shift+N', click: () => newTab(null, { private: true }) },
    { label: t('ui.reopenTab'), accelerator: 'CmdOrCtrl+Shift+T', enabled: closedTabs.length > 0, click: reopenTab },
    { type: 'separator' },
    { label: t('ui.bookmarks'), click: () => openInternal('bookmarks') },
    { label: t('ui.history'), accelerator: IS_MAC ? 'Cmd+Y' : 'Ctrl+H', click: () => openInternal('history') },
    { label: t('ui.downloads'), accelerator: 'CmdOrCtrl+J', click: () => openInternal('downloads') },
    { type: 'separator' },
    { label: t('ui.findInPage'), accelerator: 'CmdOrCtrl+F', enabled: !!tb, click: () => sendUI('find:open') },
    { label: t('ui.zoom', { n: tb ? Math.round(tb.zoom * 100) : 100 }), submenu: [
      { label: t('ui.zoomIn'), accelerator: 'CmdOrCtrl+Plus', click: () => zoom(1) },
      { label: t('ui.zoomOut'), accelerator: 'CmdOrCtrl+-', click: () => zoom(-1) },
      { label: t('ui.zoomReset'), accelerator: 'CmdOrCtrl+0', click: () => zoom(0) }] },
    { label: t('ui.print'), accelerator: 'CmdOrCtrl+P', enabled: !!tb, click: () => tb && tb.view.webContents.print() },
    { label: t('ui.fullscreen'), accelerator: 'F11', click: () => win.setFullScreen(!win.isFullScreen()) },
    { type: 'separator' },
    { label: t('ui.settings'), accelerator: 'CmdOrCtrl+,', click: () => openInternal('settings') },
    { label: t('ui.quit'), click: () => app.quit() }
  ];
  Menu.buildFromTemplate(items).popup({ window: win, x: Math.round(x), y: Math.round(y) });
}
function shieldMenu(x, y) {
  const tb = activeTab(); if (!tb) return;
  const host = hostOf(tb.url).replace(/^www\./, '');
  if (!host) return;
  const allowed = allowlist.data.includes(host);
  const items = [
    { label: t('ui.shield.title'), enabled: false },
    { label: t('ui.shield.blockedHere', { n: tb.blocked }), enabled: false },
  ];
  if (blocker.isYouTube(host)) items.push({ label: t('ui.shield.youtube', { n: tb.yt }), enabled: false });
  items.push({ type: 'separator' },
    { label: allowed ? t('ui.shield.disabledHere', { host }) : t('ui.shield.enabledHere', { host }), enabled: false },
    { label: allowed ? t('ui.shield.block') : t('ui.shield.allow'), click: () => { setAllowed(host, !allowed); tb.view.webContents.reload(); } },
    { type: 'separator' }, { label: t('ui.settings'), click: () => openInternal('settings') });
  Menu.buildFromTemplate(items).popup({ window: win, x: Math.round(x), y: Math.round(y) });
}
function setAllowed(host, allowed) {
  host = String(host || '').replace(/^www\./, '').toLowerCase();
  if (!host) return allowlist.data;
  allowlist.data = allowlist.data.filter(h => h !== host);
  if (allowed) allowlist.data.push(host);
  allowlist.save(); pushTabs();
  return allowlist.data;
}
function reopenTab() { const c = closedTabs.pop(); if (c) newTab(c.url, { title: c.title }); }
function toggleBookmark() {
  const tb = activeTab(); if (!tb || !/^https?:/.test(tb.url)) return;
  const i = bookmarks.data.findIndex(b => b.url === tb.url);
  if (i >= 0) bookmarks.data.splice(i, 1);
  else bookmarks.data.push({ id: Date.now(), title: tb.title || hostOf(tb.url), url: tb.url });
  bookmarks.save(); pushTabs(); broadcast('bookmarks', null);
}

// ---------- Raccourcis clavier ----------
function handleShortcut(input) {
  if (input.type !== 'keyDown') return false;
  const mod = IS_MAC ? input.meta : input.control;
  const k = (input.key || '').toLowerCase();
  const tb = activeTab();
  const wc = tb ? tb.view.webContents : null;
  if (k === 'f5' || (mod && k === 'r')) { if (wc) (input.shift ? wc.reloadIgnoringCache() : wc.reload()); return true; }
  if (k === 'f11') { win.setFullScreen(!win.isFullScreen()); return true; }
  if (k === 'f12' || (mod && input.alt && k === 'i')) { if (wc) wc.toggleDevTools(); return true; }
  if (k === 'escape' && overview) { setOverview(false); return true; }
  if (input.alt && !mod && (k === 'arrowleft' || k === 'arrowright') && wc) { k === 'arrowleft' ? wc.navigationHistory.goBack() : wc.navigationHistory.goForward(); return true; }
  if (k === 'tab' && input.control) {
    if (tabs.length > 1) { const i = tabs.indexOf(tb); activate(tabs[(i + (input.shift ? -1 : 1) + tabs.length) % tabs.length].id); }
    return true;
  }
  if (!mod) return false;
  if (k === 't' && input.shift) { reopenTab(); return true; }
  if (k === 't') { newTab(); return true; }
  if (k === 'n' && input.shift) { newTab(null, { private: true }); return true; }
  if (k === 'n') { newTab(); return true; }
  if (k === 'w') { if (tb) closeTab(tb.id); return true; }
  if (k === 'l') { sendUI('focusAddress'); return true; }
  if (k === 'f') { sendUI('find:open'); return true; }
  if (k === 'd') { toggleBookmark(); return true; }
  if ((k === 'h' && !IS_MAC) || (k === 'y' && IS_MAC)) { openInternal('history'); return true; }
  if (k === 'j') { openInternal('downloads'); return true; }
  if (k === ',') { openInternal('settings'); return true; }
  if (k === 'p' && wc) { wc.print(); return true; }
  if (k === '=' || k === '+') { zoom(1); return true; }
  if (k === '-') { zoom(-1); return true; }
  if (k === '0') { zoom(0); return true; }
  if (IS_MAC && (k === '[' || k === ']') && wc) { k === '[' ? wc.navigationHistory.goBack() : wc.navigationHistory.goForward(); return true; }
  if (/^[1-9]$/.test(k)) { const n = Number(k); const target = n === 9 ? tabs[tabs.length - 1] : tabs[n - 1]; if (target) activate(target.id); return true; }
  return false;
}

async function setOverview(on) {
  if (on === overview) return;
  const tb = activeTab();
  if (on) {
    if (tb) await captureThumb(tb);
    overview = true;
    if (tb) try { win.contentView.removeChildView(tb.view); } catch (e) {}
    sendUI('overview', { open: true, thumbs: Object.fromEntries(tabs.map(x => [x.id, x.thumb])) });
  } else {
    overview = false;
    sendUI('overview', { open: false });
    if (!activeTab() && tabs.length === 0) newTab();
    else if (activeTab()) { win.contentView.addChildView(activeTab().view); if (setupView) { win.contentView.removeChildView(setupView); win.contentView.addChildView(setupView); } }
  }
  layout(); pushTabs();
}

// ---------- Effacement des données ----------
async function clearData(o) {
  if (o.history) { history.data = []; history.saveNow(); closedTabs.length = 0; }
  const ds = session.defaultSession;
  if (o.cookies) await ds.clearStorageData();
  if (o.cache) { await ds.clearCache(); await ds.clearCodeCaches({}).catch(() => {}); }
  return true;
}

// ---------- Pont NOVA (pages internes, interface, assistant) ----------
function state() {
  const s = S();
  return {
    platform: process.platform === 'win32' ? 'windows' : process.platform === 'darwin' ? 'macos' : process.platform,
    platformLabel: (process.platform === 'win32' ? 'Windows' : process.platform === 'darwin' ? 'macOS' : process.platform) + ' ' + process.arch + (app.isPackaged && process.platform === 'win32' ? ' · portable' : ''),
    version: VERSION, engine: 'Chromium ' + process.versions.chrome + ' (Electron ' + process.versions.electron + ')',
    settings: s, strings, languages, stats: stats.data, favorites: bookmarks.data, recent: recent(),
    filters: { generated: blocker.meta.generated, rules: blocker.meta.rules }, dataPath: DATA, dark: nativeTheme.shouldUseDarkColors
  };
}
function applySettings(changed) {
  if ('theme' in changed) nativeTheme.themeSource = S().theme === 'auto' ? 'system' : S().theme;
  if ('language' in changed) loadStrings();
  broadcast('settings', S());
  pushTabs();
}
const SETTING_KEYS = Object.keys(DEFAULT_SETTINGS);
function cleanSettings(p) {
  const out = {};
  for (const k of Object.keys(p || {})) if (SETTING_KEYS.includes(k) && k !== 'customBackground') out[k] = p[k];
  return out;
}

const handlers = {
  getState: () => state(),
  setSettings: (a) => { const c = cleanSettings(a); Object.assign(S(), c); settings.save(); applySettings(c); return S(); },
  completeSetup: (a) => { const c = cleanSettings(a); Object.assign(S(), c, { setupDone: true }); settings.saveNow(); applySettings(c); closeSetup(); return S(); },
  getHistory: (a) => { const q = String((a && a.q) || '').toLowerCase(); return history.data.filter(h => !q || (h.title + ' ' + h.url).toLowerCase().includes(q)).slice(0, (a && a.limit) || 500); },
  deleteHistory: (a) => { history.data = history.data.filter(h => h.id !== a.id); history.save(); return true; },
  clearHistory: () => { history.data = []; history.saveNow(); return true; },
  getBookmarks: () => bookmarks.data,
  addBookmark: (a) => { if (a && /^(https?):/i.test(a.url)) { bookmarks.data.push({ id: Date.now(), title: String(a.title || '').slice(0, 200), url: a.url }); bookmarks.save(); pushTabs(); } return bookmarks.data; },
  removeBookmark: (a) => { bookmarks.data = bookmarks.data.filter(b => b.id !== a.id); bookmarks.save(); pushTabs(); return bookmarks.data; },
  updateBookmark: (a) => { const b = bookmarks.data.find(x => x.id === a.id); if (b && /^https?:/i.test(a.url)) { b.title = String(a.title || '').slice(0, 200); b.url = a.url; bookmarks.save(); } return bookmarks.data; },
  getDownloads: () => downloadsStore.data,
  clearDownloads: () => { downloadsStore.data = downloadsStore.data.filter(d => d.state === 'progress'); downloadsStore.save(); return true; },
  downloadAction: (a) => {
    const d = downloadsStore.data.find(x => x.id === a.id); if (!d) return false;
    if (a.action === 'open' && d.state === 'done') shell.openPath(d.path);
    if (a.action === 'show') shell.showItemInFolder(d.path);
    if (a.action === 'cancel') { const it = dlItems.get(d.id); if (it) it.cancel(); }
    if (a.action === 'remove') { downloadsStore.data = downloadsStore.data.filter(x => x !== d); downloadsStore.save(); }
    return true;
  },
  getStats: () => stats.data,
  resetStats: () => { stats.data = { ads: 0, trackers: 0, youtube: 0, popups: 0 }; stats.save(); return stats.data; },
  updateFilters: async () => { try { const meta = await blocker.update(); return { ok: true, filters: meta }; } catch (e) { return { ok: false, error: e.message }; } },
  getAllowlist: () => allowlist.data,
  setAllowed: (a) => setAllowed(a.host, a.allowed),
  clearData: (a) => clearData(a || {}),
  restartSetup: () => { S().setupDone = false; settings.saveNow(); showSetup(); return true; },
  openUrl: (a) => { navigate(a.url, { newTab: !!a.newTab }); return true; },
  setBackground: (a) => {
    if (!a || typeof a.data !== 'string' || !a.data.startsWith('data:image/') || a.data.length > 6e6) return null;
    S().customBackground = a.data; S().background = 'custom'; settings.save(); broadcast('settings', S()); return S();
  },
  proceedUnsafe: (a, ctx) => { const h = hostOf(a.url); if (h) blocker.bypass.add(h); if (ctx.tab && /^https?:/i.test(a.url)) { ctx.tab.url = a.url; ctx.tab.view.webContents.loadURL(a.url); } return true; },
  // Interface uniquement
  'ui.navigate': (a) => navigate(a.input, { newTab: a.newTab }),
  'ui.back': () => { const tb = activeTab(); if (tb) tb.view.webContents.navigationHistory.goBack(); },
  'ui.forward': () => { const tb = activeTab(); if (tb) tb.view.webContents.navigationHistory.goForward(); },
  'ui.reload': () => { const tb = activeTab(); if (tb) tb.view.webContents.reload(); },
  'ui.stop': () => { const tb = activeTab(); if (tb) tb.view.webContents.stop(); },
  'ui.newTab': (a) => { newTab(null, { private: !!(a && a.private) }); if (overview) setOverview(false); },
  'ui.closeTab': (a) => closeTab(a.id),
  'ui.closeAll': () => { for (const x of [...tabs]) closeTab(x.id); },
  'ui.activate': (a) => { activate(a.id); if (overview) setOverview(false); },
  'ui.moveTab': (a) => { const tb = tabById(a.id); if (!tb) return; tabs.splice(tabs.indexOf(tb), 1); tabs.splice(Math.max(0, Math.min(tabs.length, a.index)), 0, tb); pushTabs(); saveSession(); },
  'ui.menu': (a) => mainMenu(a.x, a.y),
  'ui.shield': (a) => shieldMenu(a.x, a.y),
  'ui.bookmark': () => toggleBookmark(),
  'ui.overview': (a) => setOverview(!!a.open),
  'ui.layout': (a) => { chromeHeight = Math.max(40, Math.min(200, Math.round(a.height))); layout(); },
  'ui.find': (a) => { const tb = activeTab(); if (tb && a.text) tb.view.webContents.findInPage(a.text, { forward: a.forward !== false, findNext: !!a.next }); },
  'ui.findStop': () => { const tb = activeTab(); if (tb) { tb.view.webContents.stopFindInPage('clearSelection'); tb.view.webContents.focus(); } },
  'ui.openInternal': (a) => openInternal(a.page),
  'ui.focusPage': () => { const tb = activeTab(); if (tb) tb.view.webContents.focus(); },
  'ui.ready': () => { pushTabs(); return true; },
  'ui.overlay': (a) => {
    // Les suggestions de la barre d'adresse passent au-dessus de la page le temps de la saisie.
    const tb = activeTab();
    if (a.on) { win.contentView.removeChildView(ui); win.contentView.addChildView(ui); const [w, h] = win.getContentSize(); ui.setBounds({ x: 0, y: 0, width: w, height: h }); }
    else { if (tb && !overview) { win.contentView.removeChildView(tb.view); win.contentView.addChildView(tb.view); } if (setupView) { win.contentView.removeChildView(setupView); win.contentView.addChildView(setupView); } layout(); }
    return true;
  }
};

ipcMain.handle('nova:invoke', async (e, method, argsJson) => {
  const fromUI = ui && e.sender === ui.webContents;
  const fromSetup = setupView && e.sender === setupView.webContents;
  const tab = tabByWC(e.sender);
  const fromInternal = tab && e.senderFrame && e.senderFrame === e.sender.mainFrame && e.senderFrame.url.startsWith('nova:');
  if (!fromUI && !fromSetup && !fromInternal) throw new Error('refusé');
  if (method.startsWith('ui.') && !fromUI) throw new Error('refusé');
  const fn = handlers[method];
  if (!fn) throw new Error('méthode inconnue : ' + method);
  let args = null; try { args = JSON.parse(argsJson); } catch (err) {}
  const r = await fn(args || {}, { tab });
  return JSON.stringify(r === undefined ? null : r);
});
ipcMain.on('nova:preload-config', (e, href) => {
  const tab = tabByWC(e.sender);
  const url = String(href || '');
  if (!tab || e.senderFrame !== e.sender.mainFrame) { e.returnValue = {}; return; }
  if (url.startsWith('nova:')) { e.returnValue = { internal: true }; return; }
  const host = hostOf(url);
  const allowed = blocker.isAllowlisted(host);
  e.returnValue = { inject: true, gpc: !!S().doNotTrack, popups: !!S().popups && !allowed, yt: blocker.ytRulesFor(url) };
});
ipcMain.on('nova:report', (e, kind, n) => {
  if (!['youtube', 'popups'].includes(kind)) return;
  const tab = tabByWC(e.sender); if (!tab) return;
  for (let i = 0; i < Math.min(5, Number(n) || 1); i++) countBlocked(kind, e.sender);
  if (kind === 'popups') sendUI('toast', t('ui.popupBlocked'));
});

// ---------- Démarrage ----------
function userAgent() {
  // Agent utilisateur Chrome standard (sans « Electron ») : évite les blocages de connexion Google.
  const plat = process.platform === 'win32' ? 'Windows NT 10.0; Win64; x64' : process.platform === 'darwin' ? 'Macintosh; Intel Mac OS X 10_15_7' : 'X11; Linux x86_64';
  const major = process.versions.chrome.split('.')[0];
  return `Mozilla/5.0 (${plat}) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${major}.0.0.0 Safari/537.36`;
}

app.on('second-instance', () => { if (win) { if (win.isMinimized()) win.restore(); win.focus(); } });
app.whenReady().then(() => {
  nativeTheme.themeSource = S().theme === 'auto' ? 'system' : S().theme;
  app.userAgentFallback = userAgent();
  defaultSession = session.defaultSession;
  defaultSession.setUserAgent(userAgent());
  setupProtocol(defaultSession);
  blocker.load();
  NovaBlocker.registerIpc(ipcMain, blocker);
  blocker.attach(defaultSession);
  defaultSession.on('will-download', onDownload);
  defaultSession.setPermissionRequestHandler(permissionHandler);
  defaultSession.setSpellCheckerLanguages(S().language === 'en' ? ['en-US'] : ['fr', 'en-US']);
  if (IS_MAC) Menu.setApplicationMenu(Menu.buildFromTemplate([{ role: 'appMenu' }, { role: 'editMenu' }, { role: 'windowMenu' }]));
  else Menu.setApplicationMenu(null);
  // Les téléchargements interrompus au dernier arrêt sont marqués en échec.
  for (const d of downloadsStore.data) if (d.state === 'progress') d.state = 'failed';
  createWindow();
});

let quitting = false;
app.on('before-quit', async (e) => {
  if (quitting) return;
  quitting = true;
  saveSession(true);
  for (const st of [settings, bookmarks, history, downloadsStore, stats, allowlist]) st.flush();
  if (S().clearOnExit) {
    e.preventDefault();
    try {
      history.data = []; history.saveNow(); sessionStore.data = { tabs: [], active: 0 }; sessionStore.saveNow();
      await session.defaultSession.clearStorageData(); await session.defaultSession.clearCache();
    } catch (err) {}
    app.exit(0);
  }
});
app.on('window-all-closed', () => app.quit());

// Point d'entrée de test automatisé (NOVA_SELFTEST=1) : voir tools/selftest.js
if (process.env.NOVA_SELFTEST) require('../tools/selftest')({ getWin: () => win, getUI: () => ui, getSetup: () => setupView, activate, setOverview, app, tabs, handlers, newTab, activeTab, blocker, stats, S, closeTab, navigate, history, bookmarks, DATA });
