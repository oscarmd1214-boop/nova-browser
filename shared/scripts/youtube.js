/* NOVA Browser — limitation des publicités YouTube (monde de la page, début du document).
 * Prérequis injectés juste avant ce script par la plateforme :
 *   window.__NOVA_YT_RULES__ : contenu de filters/youtube.json
 *   window.__novaReport(kind, n) : remonte un compteur à NOVA (facultatif)
 * Le script ne télécharge rien et ne contourne aucune restriction d'accès : il retire les
 * blocs publicitaires des réponses du lecteur, masque les emplacements publicitaires et
 * passe automatiquement une publicité si elle s'affiche quand même.
 * Efficacité non garantie : YouTube change régulièrement son fonctionnement. */
(function () {
  'use strict';
  if (window.__novaYTInstalled) return;
  window.__novaYTInstalled = true;
  var R = window.__NOVA_YT_RULES__ || {};
  var report = function (kind, n) { try { if (window.__novaReport) window.__novaReport(kind, n || 1); } catch (e) {} };
  var pruneKeys = (R.jsonPrune || []).map(function (k) { return k.split('.'); });

  function pruneObj(o) {
    if (!o || typeof o !== 'object') return 0;
    var n = 0;
    for (var i = 0; i < pruneKeys.length; i++) {
      var p = pruneKeys[i], cur = o;
      for (var j = 0; j < p.length - 1 && cur; j++) cur = cur[p[j]];
      if (cur && typeof cur === 'object' && Object.prototype.hasOwnProperty.call(cur, p[p.length - 1])) {
        var v = cur[p[p.length - 1]];
        if (v && (!Array.isArray(v) || v.length)) n++;
        try { delete cur[p[p.length - 1]]; } catch (e) {}
      }
    }
    return n;
  }
  function pruned(o) { try { if (pruneObj(o)) report('youtube', 1); } catch (e) {} return o; }

  // 1) Réponses JSON (navigation interne de YouTube)
  var origParse = JSON.parse;
  JSON.parse = function () { return pruned(origParse.apply(this, arguments)); };
  try { JSON.parse.toString = function () { return origParse.toString(); }; } catch (e) {}
  if (window.Response && Response.prototype.json) {
    var origJson = Response.prototype.json;
    Response.prototype.json = function () { return origJson.apply(this, arguments).then(pruned); };
  }

  // 2) Données initiales intégrées à la page de lecture
  ['ytInitialPlayerResponse', 'playerResponse'].forEach(function (name) {
    var val;
    try {
      Object.defineProperty(window, name, {
        configurable: true,
        get: function () { return val; },
        set: function (v) { val = pruned(v); }
      });
    } catch (e) {}
  });

  // 3) Masquage des emplacements publicitaires
  function addStyle() {
    if (!R.hideSelectors || !R.hideSelectors.length) return;
    var css = R.hideSelectors.map(function (s) { return s + '{display:none!important}'; }).join('\n');
    var st = document.createElement('style');
    st.id = 'nova-yt-style';
    st.textContent = css;
    (document.head || document.documentElement).appendChild(st);
  }
  if (document.documentElement) addStyle();
  else document.addEventListener('readystatechange', addStyle, { once: true });

  // 4) Si une publicité s'affiche malgré tout : la passer automatiquement
  var skipSel = (R.skipSelectors || []).join(',');
  var adSel = R.adShowingSelector || '.html5-video-player.ad-showing';
  var inAd = false, saved = null;
  setInterval(function () {
    var player = document.querySelector(adSel);
    if (player) {
      var video = player.querySelector('video');
      if (!inAd) {
        inAd = true;
        report('youtube', 1);
        if (video) saved = { muted: video.muted, rate: video.playbackRate };
      }
      if (skipSel) {
        var btn = document.querySelector(skipSel);
        if (btn) { try { btn.click(); } catch (e) {} }
      }
      if (video) {
        try { video.muted = true; } catch (e) {}
        try { if (isFinite(video.duration) && video.duration > 0 && video.currentTime < video.duration - 0.25) video.currentTime = video.duration - 0.1; } catch (e) {}
        try { video.playbackRate = 16; } catch (e) {}
      }
    } else if (inAd) {
      inAd = false;
      var v = document.querySelector('.html5-video-player video');
      if (v && saved) {
        try { v.playbackRate = saved.rate || 1; v.muted = saved.muted; } catch (e) {}
      }
      saved = null;
    }
  }, 250);
})();
