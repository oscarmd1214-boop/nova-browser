'use strict';
// Bloqueur NOVA pour Electron : moteur Ghostery (syntaxe EasyList/uBlock complète, filtres
// cosmétiques et scriptlets) + listes NOVA (traqueurs, sites dangereux, règles YouTube).
const fs = require('fs');
const path = require('path');
const { ElectronBlocker, fromElectronDetails, adsAndTrackingLists, fetchLists, fetchResources, Request } = require('@ghostery/adblocker-electron');
const { parse } = require('tldts-experimental');

const PRELOAD_PATH = require.resolve('@ghostery/adblocker-electron-preload');
const LISTS = [...adsAndTrackingLists, 'https://easylist-downloads.adblockplus.org/liste_fr.txt'];
const MALWARE_LISTS = ['https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-hosts.txt',
  'https://malware-filter.gitlab.io/malware-filter/phishing-filter-hosts.txt'];

function hostIn(set, host) {
  if (!host) return false;
  let h = host.toLowerCase();
  while (true) {
    if (set.has(h)) return true;
    const i = h.indexOf('.');
    if (i < 0) return false;
    h = h.slice(i + 1);
  }
}
function globMatch(url, pattern) {
  const parts = pattern.split('*');
  let pos = 0;
  for (const p of parts) { if (!p) continue; const i = url.indexOf(p, pos); if (i < 0) return false; pos = i + p.length; }
  return true;
}
function hostOf(u) { try { return new URL(u).hostname.toLowerCase(); } catch (e) { return ''; } }
function domainOf(u) { try { return parse(u).domain || hostOf(u); } catch (e) { return hostOf(u); } }

class NovaBlocker {
  constructor(opts) {
    this.assetsDir = opts.assetsDir;
    this.sharedDir = opts.sharedDir;
    this.dataDir = opts.dataDir;
    this.getSettings = opts.getSettings;
    this.isAllowlisted = opts.isAllowlisted;
    this.pageUrlFor = opts.pageUrlFor;        // (webContents) => URL de la page principale
    this.onBlocked = opts.onBlocked;          // (kind, webContents) => void
    this.onDangerous = opts.onDangerous;      // (webContents, url) => void
    this.bypass = new Set();
    this.engine = null;
    this.meta = { generated: null, rules: 0 };
    this.sessions = new Set();
  }

  load() {
    const userBin = path.join(this.dataDir, 'filters', 'engine.bin');
    const userMeta = path.join(this.dataDir, 'filters', 'engine.json');
    let bin = path.join(this.assetsDir, 'engine.bin'), meta = path.join(this.assetsDir, 'engine.json');
    if (fs.existsSync(userBin) && fs.existsSync(userMeta)) { bin = userBin; meta = userMeta; }
    try { this.engine = ElectronBlocker.deserialize(new Uint8Array(fs.readFileSync(bin))); this.meta = JSON.parse(fs.readFileSync(meta, 'utf8')); }
    catch (e) {
      console.error('[blocker] moteur utilisateur illisible, retour au moteur embarqué', e.message);
      this.engine = ElectronBlocker.deserialize(new Uint8Array(fs.readFileSync(path.join(this.assetsDir, 'engine.bin'))));
      this.meta = JSON.parse(fs.readFileSync(path.join(this.assetsDir, 'engine.json'), 'utf8'));
    }
    const nf = JSON.parse(fs.readFileSync(path.join(this.sharedDir, 'filters', 'nova-filters.json'), 'utf8'));
    this.trackers = new Set([...nf.trackers, ...nf.trackers3p]);
    this.malware = new Set(nf.malware);
    const userMal = path.join(this.dataDir, 'filters', 'malware.txt');
    if (fs.existsSync(userMal)) for (const h of fs.readFileSync(userMal, 'utf8').split('\n')) if (h) this.malware.add(h);
    this.youtube = JSON.parse(fs.readFileSync(path.join(this.sharedDir, 'filters', 'youtube.json'), 'utf8'));
    const userYt = path.join(this.dataDir, 'filters', 'youtube.json');
    if (fs.existsSync(userYt)) { try { const y = JSON.parse(fs.readFileSync(userYt, 'utf8')); if (y.format === 1) this.youtube = y; } catch (e) {} }
    this.ytHosts = new Set(this.youtube.hosts);
    this.ytDomains = new Set(this.youtube.blockDomains);
  }

  isYouTube(host) { return hostIn(this.ytHosts, host); }
  isMalware(host) { return hostIn(this.malware, host) && !this.bypass.has(host); }
  ytRulesFor(url) {
    const s = this.getSettings();
    const host = hostOf(url);
    if (!s.youtube || !this.isYouTube(host) || this.isAllowlisted(host)) return null;
    return this.youtube;
  }

  attach(session) {
    if (this.sessions.has(session)) return;
    this.sessions.add(session);
    session.registerPreloadScript({ type: 'frame', filePath: PRELOAD_PATH });
    session.webRequest.onBeforeRequest({ urls: ['<all_urls>'] }, (d, cb) => this.onBeforeRequest(d, cb));
    session.webRequest.onBeforeSendHeaders({ urls: ['<all_urls>'] }, (d, cb) => this.onBeforeSendHeaders(d, cb));
    session.webRequest.onHeadersReceived({ urls: ['<all_urls>'] }, (d, cb) => this.onHeadersReceived(d, cb));
  }

  static registerIpc(ipcMain, self) {
    ipcMain.handle('@ghostery/adblocker/inject-cosmetic-filters', (event, url, msg) => {
      const s = self.getSettings();
      if (!s.adblock || !self.engine) return;
      const top = self.pageUrlFor(event.sender) || url;
      if (self.isAllowlisted(hostOf(top))) return;
      return self.engine.onInjectCosmeticFilters(event, url, msg);
    });
    ipcMain.handle('@ghostery/adblocker/is-mutation-observer-enabled', () => !!(self.engine && self.engine.config.enableMutationObserver));
  }

  onBeforeRequest(details, cb) {
    try {
      const url = details.url;
      if (!/^(https?|wss?):/i.test(url)) return cb({});
      const s = this.getSettings();
      const wc = details.webContents;
      const host = hostOf(url);
      if (details.resourceType === 'mainFrame') {
        if (s.safeBrowsing && this.isMalware(host)) { cb({ cancel: true }); if (wc) this.onDangerous(wc, url); return; }
        return cb({});
      }
      if (details.resourceType === 'subFrame' && s.safeBrowsing && this.isMalware(host)) { this.onBlocked('ads', wc); return cb({ cancel: true }); }
      const pageUrl = (wc && this.pageUrlFor(wc)) || details.referrer || '';
      const pageHost = hostOf(pageUrl);
      if (pageHost && this.isAllowlisted(pageHost)) return cb({});
      const onYT = this.isYouTube(pageHost);
      if (s.youtube && onYT) {
        if (hostIn(this.ytDomains, host) || this.youtube.blockUrlContains.some(p => globMatch(url, p))) { this.onBlocked('youtube', wc); return cb({ cancel: true }); }
      }
      if (!s.adblock && !s.trackers) return cb({});
      const isTracker = hostIn(this.trackers, host);
      if (isTracker && !s.trackers) return cb({});
      if (!isTracker && !s.adblock) return cb({});
      const req = Request.fromRawDetails({ requestId: String(details.id), url, sourceUrl: pageUrl || details.referrer, type: details.resourceType || 'other',
        tabId: details.webContentsId, _originalRequestDetails: details });
      if (req.type === 'other') req.guessTypeOfRequest();
      const { redirect, match } = this.engine.match(req);
      if (redirect) { this.onBlocked(onYT ? 'youtube' : (isTracker ? 'trackers' : 'ads'), wc); return cb({ redirectURL: redirect.dataUrl }); }
      if (match) { this.onBlocked(onYT ? 'youtube' : (isTracker ? 'trackers' : 'ads'), wc); return cb({ cancel: true }); }
      if (isTracker && s.trackers && pageUrl && domainOf(url) !== domainOf(pageUrl)) { this.onBlocked('trackers', wc); return cb({ cancel: true }); }
      cb({});
    } catch (e) { console.error('[blocker]', e); cb({}); }
  }

  isThirdParty(details) {
    if (details.resourceType === 'mainFrame') return false;
    const wc = details.webContents;
    const pageUrl = (wc && this.pageUrlFor(wc)) || '';
    if (!pageUrl || !/^https?:/.test(pageUrl)) return false;
    return domainOf(details.url) !== domainOf(pageUrl);
  }

  onBeforeSendHeaders(details, cb) {
    const s = this.getSettings();
    const h = details.requestHeaders;
    if (s.doNotTrack) { h['DNT'] = '1'; h['Sec-GPC'] = '1'; }
    if (s.cookies === 'block-all' || (s.cookies === 'block-third-party' && this.isThirdParty(details))) {
      for (const k of Object.keys(h)) if (k.toLowerCase() === 'cookie') delete h[k];
    }
    cb({ requestHeaders: h });
  }

  onHeadersReceived(details, cb) {
    const s = this.getSettings();
    const strip = s.cookies === 'block-all' || (s.cookies === 'block-third-party' && this.isThirdParty(details));
    const finish = (res) => {
      let headers = (res && res.responseHeaders) || details.responseHeaders;
      if (strip && headers) { headers = Object.assign({}, headers); for (const k of Object.keys(headers)) if (k.toLowerCase() === 'set-cookie') delete headers[k]; return cb({ responseHeaders: headers }); }
      cb(res && res.responseHeaders ? { responseHeaders: headers } : {});
    };
    try {
      const pageUrl = (details.webContents && this.pageUrlFor(details.webContents)) || details.url;
      if (s.adblock && this.engine && !this.isAllowlisted(hostOf(pageUrl))) this.engine.onHeadersReceived(details, finish);
      else finish({});
    } catch (e) { finish({}); }
  }

  async update() {
    const dir = path.join(this.dataDir, 'filters');
    fs.mkdirSync(dir, { recursive: true });
    const lists = await fetchLists(fetch, LISTS);
    const resources = await fetchResources(fetch);
    const engine = ElectronBlocker.parse(lists.join('\n'), { enableCompression: true, loadCosmeticFilters: true, loadNetworkFilters: true });
    engine.updateResources(resources, '' + resources.length);
    const f = engine.getFilters();
    const meta = { generated: new Date().toISOString(), lists: LISTS.length, rules: f.networkFilters.length + f.cosmeticFilters.length };
    fs.writeFileSync(path.join(dir, 'engine.bin'), engine.serialize());
    fs.writeFileSync(path.join(dir, 'engine.json'), JSON.stringify(meta));
    this.engine = engine; this.meta = meta;
    try {
      const mal = new Set();
      for (const u of MALWARE_LISTS) {
        const r = await fetch(u); if (!r.ok) continue;
        for (let line of (await r.text()).split(/\r?\n/)) {
          line = line.trim(); if (!line || line[0] === '#') continue;
          const p = line.split(/\s+/); const h = (p[1] || p[0]).toLowerCase();
          if (/^[a-z0-9][a-z0-9.-]*\.[a-z0-9-]{2,}$/.test(h)) mal.add(h);
        }
      }
      if (mal.size > 1000) { fs.writeFileSync(path.join(dir, 'malware.txt'), [...mal].join('\n')); for (const h of mal) this.malware.add(h); }
    } catch (e) { console.error('[blocker] listes malveillantes', e.message); }
    return meta;
  }
}

module.exports = { NovaBlocker, hostOf, hostIn };
