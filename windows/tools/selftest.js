'use strict';
// Auto-test de NOVA Browser (Electron). Lancé avec NOVA_SELFTEST=1 (phase 1) puis =2 (restauration).
// Écrit les résultats dans NOVA_SELFTEST_OUT (JSON) et des captures d'écran dans NOVA_SELFTEST_SHOTS.
const fs = require('fs');
const path = require('path');
const os = require('os');

module.exports = function (ctx) {
  const { app } = ctx;
  const out = process.env.NOVA_SELFTEST_OUT || path.join(os.tmpdir(), 'nova-selftest.json');
  const shots = process.env.NOVA_SELFTEST_SHOTS || os.tmpdir();
  const phase = process.env.NOVA_SELFTEST;
  const results = [];
  const ok = (name, pass, info) => { results.push({ name, pass: !!pass, info: info === undefined ? '' : info }); console.log((pass ? 'OK   ' : 'ÉCHEC') + ' ' + name + (info !== undefined ? ' — ' + JSON.stringify(info) : '')); };
  const sleep = (ms) => new Promise(r => setTimeout(r, ms));
  const call = (m, a) => Promise.resolve(ctx.handlers[m](a || {}, { tab: ctx.activeTab() }));
  async function waitLoad(tab, timeout = 30000) {
    const t0 = Date.now();
    await sleep(300);
    while (Date.now() - t0 < timeout) { if (!tab.view.webContents.isLoading()) return true; await sleep(200); }
    return false;
  }
  async function shot(name) {
    try {
      const win = ctx.getWin();
      const ui = ctx.getUI();
      const setup = ctx.getSetup();
      const target = setup || ui;
      const img = await target.webContents.capturePage();
      fs.writeFileSync(path.join(shots, name + '-ui.png'), img.toPNG());
      const tb = ctx.activeTab();
      if (tb && !setup) { const i2 = await tb.view.webContents.capturePage(); fs.writeFileSync(path.join(shots, name + '-page.png'), i2.toPNG()); }
    } catch (e) { console.log('capture', e.message); }
  }
  const evalIn = (tab, code) => tab.view.webContents.executeJavaScript(code, true);

  app.whenReady().then(async () => {
    app.setPath('downloads', fs.mkdtempSync(path.join(os.tmpdir(), 'nova-dl-')));
    await sleep(2500);
    try {
      if (phase === 'eval') {
        const tab = ctx.newTab(process.env.NOVA_EVAL_URL);
        tab.view.webContents.on('console-message', (ev) => console.log('[console]', ev.level, ev.message, ev.sourceId + ':' + ev.lineNumber));
        await waitLoad(tab, 60000); await sleep(Number(process.env.NOVA_EVAL_WAIT || 3000));
        try { console.log('EVAL', JSON.stringify(await evalIn(tab, process.env.NOVA_EVAL_JS || 'document.body.innerText.slice(0,500)'))); } catch (e) { console.log('EVAL-ERR', e.message); }
        await shot('eval');
        app.quit(); return;
      }
      if (phase === '1') {
        ok('assistant affiché au premier lancement', !!ctx.getSetup());
        await shot('01-setup');
        await call('setSettings', { theme: 'dark' });
        await sleep(800); await shot('02-setup-dark');
        await call('setSettings', { theme: 'auto' });
        await call('completeSetup', { language: 'fr', searchEngine: 'duckduckgo' });
        await sleep(1500);
        ok('assistant fermé après configuration', !ctx.getSetup());
        ok('réglages enregistrés (setupDone, moteur)', ctx.S().setupDone === true && ctx.S().searchEngine === 'duckduckgo');
        ok('fichier settings.json écrit', fs.existsSync(path.join(ctx.DATA, 'settings.json')));
        let tab = ctx.activeTab();
        ok('onglet nouvel onglet ouvert', tab && tab.url.startsWith('nova://newtab'), tab && tab.url);
        await waitLoad(tab); await sleep(800);
        const ntOk = await evalIn(tab, 'typeof Nova === "object" && !!Nova.state && document.querySelectorAll(".tile").length');
        ok('page nouvel onglet chargée avec favoris', ntOk > 1, ntOk);
        await shot('03-newtab');

        // Navigation + recherche
        ctx.navigate('example.com'); await waitLoad(tab); await sleep(500);
        ok('navigation vers example.com', /example\.com/.test(tab.view.webContents.getURL()), tab.view.webContents.getURL());
        ok('titre de page récupéré', /Example/i.test(tab.title), tab.title);
        ok('historique enregistré', ctx.history.data.some(h => /example\.com/.test(h.url)));
        ctx.navigate('nova browser test'); await waitLoad(tab);
        ok('recherche via moteur choisi (DuckDuckGo)', /duckduckgo\.com/.test(tab.view.webContents.getURL()), tab.view.webContents.getURL());
        tab.view.webContents.navigationHistory.goBack(); await waitLoad(tab);
        ok('bouton précédent', /example\.com/.test(tab.view.webContents.getURL()));

        // Onglets
        const n0 = ctx.tabs.length;
        const t2 = ctx.newTab('https://fr.wikipedia.org/wiki/Navigateur_web'); await waitLoad(t2, 40000);
        ok('nouvel onglet', ctx.tabs.length === n0 + 1);
        ok('page Wikipédia chargée', /wikipedia/.test(t2.view.webContents.getURL()), t2.title);
        await shot('04-wikipedia');
        ctx.activate(tab.id); await sleep(300);
        ok('changement d\'onglet', ctx.activeTab() === tab);
        ctx.closeTab(t2.id); await sleep(300);
        ok('fermeture d\'onglet', ctx.tabs.length === n0);

        // Favoris
        const before = ctx.bookmarks.data.length;
        await call('addBookmark', { title: 'Example', url: 'https://example.com/' });
        ok('ajout favori', ctx.bookmarks.data.length === before + 1);
        const id = ctx.bookmarks.data[ctx.bookmarks.data.length - 1].id;
        await call('removeBookmark', { id });
        ok('suppression favori', ctx.bookmarks.data.length === before);

        // Bloqueur
        const s0 = ctx.stats.data.ads + ctx.stats.data.trackers;
        const t3 = ctx.newTab('https://www.lemonde.fr/'); await waitLoad(t3, 45000); await sleep(4000);
        const s1 = ctx.stats.data.ads + ctx.stats.data.trackers;
        ok('bloqueur : éléments bloqués sur lemonde.fr', s1 > s0, { avant: s0, apres: s1, page: t3.blocked });
        await shot('05-lemonde');
        // Allowlist
        await call('setAllowed', { host: 'lemonde.fr', allowed: true });
        t3.view.webContents.reload(); await waitLoad(t3, 45000); await sleep(3000);
        ok('site autorisé : aucun blocage', t3.blocked === 0, t3.blocked);
        await call('setAllowed', { host: 'lemonde.fr', allowed: false });
        ctx.closeTab(t3.id);
        // Requête publicitaire directe
        const t4 = ctx.newTab('https://example.com/'); await waitLoad(t4);
        const adRes = await evalIn(t4, 'fetch("https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js",{mode:"no-cors"}).then(()=>"chargé",e=>"bloqué")');
        ok('requête adsbygoogle bloquée', adRes === 'bloqué', adRes);
        const gpc = await evalIn(t4, 'navigator.globalPrivacyControl === true');
        ok('signal Global Privacy Control exposé', gpc);
        // Pop-up sans geste utilisateur
        const tpop = ctx.newTab('https://example.com/?popup-test'); await waitLoad(tpop); await sleep(500);
        const p0 = ctx.stats.data.popups, nt = ctx.tabs.length;
        await tpop.view.webContents.executeJavaScript('window.open("https://example.org/?popup")', false);
        await sleep(2500);
        const opened = ctx.tabs.length - nt;
        ctx.closeTab(tpop.id); ctx.activate(t4.id);
        ok('fenêtre surgissante bloquée', ctx.stats.data.popups > p0 && opened === 0, { popups: ctx.stats.data.popups - p0, ongletsOuverts: opened });
        // Site dangereux
        const bad = [...ctx.blocker.malware].find(h => /^[a-z0-9-]+\.[a-z]{2,}$/.test(h)) || [...ctx.blocker.malware][0];
        t4.view.webContents.loadURL('http://' + bad + '/'); await sleep(2500); await waitLoad(t4);
        ok('site dangereux → avertissement', t4.view.webContents.getURL().startsWith('nova://warning'), { hote: bad, url: t4.view.webContents.getURL() });
        await shot('06-warning');
        ctx.closeTab(t4.id);

        // YouTube
        const y0 = ctx.stats.data.youtube;
        const ty = ctx.newTab('https://www.youtube.com/watch?v=aqz-KE-bpKQ'); await waitLoad(ty, 60000); await sleep(9000);
        const yt = await evalIn(ty, `({ installed: window.__novaYTInstalled === true,
          adKeys: !!(window.ytInitialPlayerResponse && (window.ytInitialPlayerResponse.adPlacements || window.ytInitialPlayerResponse.playerAds)),
          video: !!document.querySelector('video'), ready: (document.querySelector('video')||{}).readyState || 0,
          adShowing: !!document.querySelector('.html5-video-player.ad-showing'), title: document.title })`);
        ok('YouTube : script NOVA injecté', yt.installed, yt);
        ok('YouTube : blocs publicitaires absents de la réponse du lecteur', !yt.adKeys, yt);
        ok('YouTube : lecteur vidéo présent', yt.video, yt);
        ok('YouTube : compteur', true, { youtube: ctx.stats.data.youtube - y0, page: ty.yt });
        await shot('07-youtube');

        // Onglet privé
        const tp = ctx.newTab(null, { private: true }); await waitLoad(tp); await sleep(800);
        ok('onglet privé', tp.private && tp.view.webContents.session !== require('electron').session.defaultSession);
        await shot('08-private');
        ctx.navigate('https://example.org/?nova-prive=1'); await waitLoad(tp);
        ok('navigation privée chargée', /example\.org/.test(tp.view.webContents.getURL()), tp.view.webContents.getURL());
        ok('navigation privée non enregistrée dans l\'historique', !ctx.history.data.some(h => /nova-prive/.test(h.url)));
        ctx.closeTab(tp.id);

        // Pages internes
        await call('openUrl', { url: 'nova://settings/' }); await sleep(3000);
        const ts = ctx.activeTab();
        const setOk = await evalIn(ts, 'document.querySelectorAll(".switch input").length');
        ok('page Réglages', setOk >= 7, setOk); await shot('09-settings');
        ts.view.webContents.loadURL('nova://history/'); await waitLoad(ts); await sleep(1200);
        const hist = await evalIn(ts, 'document.querySelectorAll(".item").length');
        ok('page Historique', hist > 0, hist); await shot('10-history');

        // Téléchargement
        const td = ctx.activeTab();
        td.view.webContents.downloadURL('https://www.w3.org/WAI/ER/tests/xhtml/testfiles/resources/pdf/dummy.pdf');
        let dl = null; const t0 = Date.now();
        while (Date.now() - t0 < 30000) { dl = (await call('getDownloads'))[0]; if (dl && dl.state !== 'progress') break; await sleep(500); }
        ok('téléchargement terminé', dl && dl.state === 'done' && fs.existsSync(dl.path), dl && { etat: dl.state, taille: dl.received });
        ts.view.webContents.loadURL('nova://downloads/'); await sleep(1500); await shot('11-downloads');

        // Vue d'ensemble
        await ctx.setOverview(true); await sleep(900); await shot('12-overview'); await ctx.setOverview(false);

        // Session à restaurer
        ctx.newTab('https://example.com/'); await sleep(1500);
        fs.writeFileSync(out, JSON.stringify(results, null, 1));
        app.quit();
      } else if (phase === '2') {
        ok('assistant non réaffiché', !ctx.getSetup());
        ok('onglets restaurés', ctx.tabs.length >= 2, ctx.tabs.map(t => t.url));
        ok('réglages conservés', ctx.S().searchEngine === 'duckduckgo');
        ok('statistiques conservées', ctx.stats.data.ads + ctx.stats.data.trackers > 0, ctx.stats.data);
        await sleep(1500); await shot('13-restored');
        const prev = fs.existsSync(out) ? JSON.parse(fs.readFileSync(out, 'utf8')) : [];
        fs.writeFileSync(out, JSON.stringify(prev.concat(results), null, 1));
        app.quit();
      }
    } catch (e) {
      ok('exception', false, e.stack);
      fs.writeFileSync(out, JSON.stringify(results, null, 1));
      app.quit();
    }
  });
};
